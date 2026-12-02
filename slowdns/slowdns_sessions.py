#!/usr/bin/env python3
"""Snapshot sesi SlowDNS dari jejak sshd + journal slowdns.

Binary SlowDNS tidak mencatat 'begin/end session', jadi sesi diambil dari
autentikasi sshd (user, IP, waktu) dan proses sshd yang masih hidup.
Dipanggil cron tiap menit: slowdns_sessions.py snapshot
Menyimpan state ke logs/slowdns_sessions.jsonl (satu baris JSON per sesi).
"""
import datetime
import json
import os
import re
import subprocess
import time

BASE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(BASE, "logs", "slowdns_sessions.jsonl")
UNIT = "slowdns"
WINDOW = "-120min"
KEEP = 500


def is_jualan(user):
    try:
        for line in open("/etc/passwd"):
            p = line.split(":")
            if p[0] == user:
                return p[6].strip() == "/bin/false"
    except OSError:
        pass
    return False


def run(cmd):
    try:
        return subprocess.run(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, timeout=30,
        ).stdout
    except Exception:
        return ""


def parse_ts(s):
    try:
        if len(s) >= 5 and s[-5] in "+-" and s[-4:].isdigit():
            s = s[:-2] + ":" + s[-2:]
        return datetime.datetime.fromisoformat(s).timestamp()
    except Exception:
        return None


def slowdns_events():
    out = run(["journalctl", "-u", UNIT, "--since", WINDOW,
               "--no-pager", "-o", "short-iso"])
    events = []
    for line in out.splitlines():
        parts = line.split(" ", 1)
        if len(parts) < 2:
            continue
        ts = parse_ts(parts[0])
        if ts is not None and "DNS mode" in parts[1]:
            events.append((ts, parts[1].strip()))
    return events


def sshd_auth():
    out = run(["journalctl", "-u", "sshd", "--since", WINDOW,
               "--no-pager", "-o", "short-iso"])
    events = []
    for line in out.splitlines():
        parts = line.split(" ", 1)
        if len(parts) < 2:
            continue
        ts = parse_ts(parts[0])
        if ts is None:
            continue
        m = re.search(r"Accepted (?:password|publickey) for (\S+) from (\S+)", parts[1])
        if m and is_jualan(m.group(1)):
            events.append((ts, m.group(1), m.group(2)))
    return events


def sshd_procs():
    out = run(["ps", "-eo", "user:40=,pid=,lstart=,comm="])
    res = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) < 8:
            continue
        user, pid, comm = p[0], p[1], p[-1]
        if user == "root" or not comm.startswith("sshd") or not is_jualan(user):
            continue
        try:
            dt = datetime.datetime.strptime(" ".join(p[2:-1]), "%a %b %d %H:%M:%S %Y")
            res[pid] = {"user": user, "start": dt.timestamp()}
        except Exception:
            pass
    return res


def hex_ip4_to_decimal(hex_ip):
    """Ubah 8-digit hex IP dari /proc/net/tcp (little-endian) jadi 'a.b.c.d'."""
    try:
        b = bytes.fromhex(hex_ip)
        b = b[::-1]  # balik urutan byte (host byte order -> network byte order)
        return f"{b[0]}.{b[1]}.{b[2]}.{b[3]}"
    except (ValueError, IndexError):
        return None


def parse_addr_port(addr):
    """'127.0.0.1:22' -> ('127.0.0.1', 22); '[::1]:22' -> ('::1', 22)"""
    if addr.startswith("["):
        rb = addr.find("]")
        if rb == -1:
            return None, None
        ip = addr[1:rb]
        rest = addr[rb + 1:]
        if rest.startswith(":"):
            try:
                return ip, int(rest[1:])
            except ValueError:
                return ip, None
        return ip, None
    try:
        host, port = addr.rsplit(":", 1)
        return host, int(port)
    except ValueError:
        return addr, None


def socket_bytes(procs):
    """Perolehi bytes_sent/bytes_received per PID lewat /proc (fallback bila ss -p tidak tampilkan proses).

    ss -ti -n punya bytes_sent/bytes_received tapi tanpa PID.
    /proc/net/tcp punya inode tapi tanpa bytes.
    Gabungkan keduanya via (local_addr:port, remote_addr:port) + inode dari /proc/[pid]/fd.
    """
    # 1. inode -> pid dari /proc/[pid]/fd/*
    inode_to_pid = {}
    for pid in procs:
        try:
            for fd_name in os.listdir(f"/proc/{pid}/fd"):
                try:
                    link = os.readlink(f"/proc/{pid}/fd/{fd_name}")
                    if link.startswith("socket:["):
                        inode_to_pid[link[8:-1]] = pid
                except OSError:
                    pass
        except OSError:
            pass

    # 2. (laddr_decimal, lport, raddr_decimal, rport) -> inode dari /proc/net/tcp (IPv4)
    addr_to_inode = {}
    try:
        with open("/proc/net/tcp") as f:
            next(f)  # header
            for line in f:
                p = line.split()
                if len(p) < 11:
                    continue
                try:
                    local = p[1]
                    remote = p[2]
                    # Inode: scan field dari index 9, ambil angka pertama > 10000
                    # (hindari uid=0, timeout=0, refcount=1, dst yang kecil)
                    inode = None
                    for idx in range(9, len(p)):
                        if p[idx].isdigit() and int(p[idx]) > 10000:
                            inode = p[idx]
                            break
                    if not inode:
                        continue
                    laddr_h, lport_h = local.rsplit(":", 1)
                    raddr_h, rport_h = remote.rsplit(":", 1)
                    laddr = hex_ip4_to_decimal(laddr_h)
                    raddr = hex_ip4_to_decimal(raddr_h)
                    if laddr is None or raddr is None:
                        continue
                    lport = int(lport_h, 16)
                    rport = int(rport_h, 16)
                except (ValueError, IndexError):
                    continue
                addr_to_inode[(laddr, lport, raddr, rport)] = inode
    except OSError:
        pass

    # 3. Ambil bytes dari ss -ti -n, cocokkan via address:port -> inode -> pid
    totals = {pid: {"up": 0, "down": 0} for pid in procs}
    out = run(["ss", "-ti", "-n"])
    if not out:
        return totals

    lines = out.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        parts = line.split()
        if len(parts) >= 5 and parts[0] in ("ESTAB", "SYN-RECV", "CLOSE-WAIT", "FIN-WAIT", "TIME-WAIT"):
            try:
                local = parts[3]
                remote = parts[4]
                laddr, lport = parse_addr_port(local)
                raddr, rport = parse_addr_port(remote)
                if laddr is None or lport is None or raddr is None or rport is None:
                    i += 1
                    continue
                key = (laddr, lport, raddr, rport)
            except (ValueError, IndexError):
                i += 1
                continue
            nxt = lines[i + 1] if i + 1 < len(lines) else ""
            bs = re.search(r"bytes_sent:(\d+)", nxt)
            br = re.search(r"bytes_received:(\d+)", nxt)
            if bs or br:
                inode = addr_to_inode.get(key)
                if inode and inode in inode_to_pid:
                    pid = inode_to_pid[inode]
                    if bs:
                        totals[pid]["up"] += int(bs.group(1))
                    if br:
                        totals[pid]["down"] += int(br.group(1))
        i += 1

    return totals


def load():
    recs = {}
    try:
        with open(STATE) as f:
            for line in f:
                r = json.loads(line)
                recs[r["session"]] = r
    except (OSError, ValueError):
        pass
    return recs


def save(recs):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    rows = sorted(recs.values(), key=lambda r: r.get("start", 0))[-KEEP:]
    with open(tmp, "w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    os.replace(tmp, STATE)


def main():
    events = slowdns_events()
    auth = sshd_auth()
    procs = sshd_procs()
    totals = socket_bytes(procs)

    recs = load()
    for ts, user, ip in auth:
        sid = "%s@%s@%d" % (user, ip, int(ts))
        if sid in recs:
            continue
        recs[sid] = {
            "session": sid,
            "user": user,
            "ip": ip,
            "start": ts,
            "end": None,
            "up": 0,
            "down": 0,
            "status": "live",
            "matched": False,
        }

    used = set()
    for pid, info in procs.items():
        cand = [r for r in recs.values()
                if r.get("status") == "live" and r.get("user") == info["user"]
                and r["session"] not in used]
        if not cand:
            continue
        r = sorted(cand, key=lambda x: abs(x["start"] - info["start"]))[0]
        used.add(r["session"])
        b = totals[pid]
        r["up"] = b["up"]
        r["down"] = b["down"]
        r["matched"] = True

    for r in recs.values():
        if r.get("status") == "live" and r["session"] not in used:
            if r.get("matched"):
                # Diproses sebelumnya tapi proses sudah mati -> tandai done
                r["end"] = int(time.time())
                r["status"] = "done"
            # Belum pernah matched: biarkan live untuk snapshot berikutnya

    save(recs)
    live = sum(1 for r in recs.values() if r.get("status") == "live")
    print("slowdns_sessions: %d sesi, %d live, %d event service" %
          (len(recs), live, len(events)))


if __name__ == "__main__":
    main()
