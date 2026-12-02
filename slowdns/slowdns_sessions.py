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


def socket_bytes(procs):
    out = run(["ss", "-ti", "-n", "-p"])
    totals = {pid: {"up": 0, "down": 0} for pid in procs}
    lines = out.splitlines()
    for i, line in enumerate(lines):
        if "users:((" not in line:
            continue
        m = re.search(r"pid=(\d+)", line)
        if not m or m.group(1) not in totals:
            continue
        nxt = lines[i + 1] if i + 1 < len(lines) else ""
        for key, attr in (("bytes_sent", "up"), ("bytes_received", "down")):
            mm = re.search(key + r":(\d+)", nxt)
            if mm:
                totals[m.group(1)][attr] += int(mm.group(1))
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

    for r in recs.values():
        if r.get("status") == "live" and r["session"] not in used:
            r["end"] = int(time.time())
            r["status"] = "done"

    save(recs)
    live = sum(1 for r in recs.values() if r.get("status") == "live")
    print("slowdns_sessions: %d sesi, %d live, %d event service" %
          (len(recs), live, len(events)))


if __name__ == "__main__":
    main()
