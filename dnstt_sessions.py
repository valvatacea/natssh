#!/usr/bin/env python3
"""Snapshot sesi DNSTT dari journal natssh-dnstt + counter socket sshd-session.

Dipanggil cron tiap menit:  dnstt_sessions.py snapshot
Menyimpan state ke logs/dnstt_sessions.jsonl (satu baris JSON per sesi).
"""
import datetime
import json
import os
import re
import subprocess
import sys
import time

BASE = os.path.dirname(os.path.abspath(__file__))


def is_jualan(user):
    try:
        for line in open("/etc/passwd"):
            p = line.split(":")
            if p[0] == user:
                return p[6].strip() == "/bin/false"
    except OSError:
        pass
    return False
STATE = os.path.join(BASE, "logs", "dnstt_sessions.jsonl")
UNIT = "natssh-dnstt"
WINDOW = "-120min"
KEEP = 500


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
        # Python 3.9 belum menerima "+0000" (tanpa titik dua)
        if len(s) >= 5 and s[-5] in "+-" and s[-4:].isdigit():
            s = s[:-2] + ":" + s[-2:]
        return datetime.datetime.fromisoformat(s).timestamp()
    except Exception:
        return None


def read_journal():
    out = run(["journalctl", "-u", UNIT, "--since", WINDOW,
               "--no-pager", "-o", "short-iso"])
    begins, ends, streams = {}, {}, {}
    for line in out.splitlines():
        parts = line.split(" ", 1)
        if len(parts) < 2:
            continue
        ts = parse_ts(parts[0])
        if ts is None:
            continue
        msg = parts[1]
        m = re.search(r"begin session ([0-9a-f]{8})", msg)
        if m:
            begins[m.group(1)] = ts
            continue
        m = re.search(r"end session ([0-9a-f]{8})", msg)
        if m:
            ends[m.group(1)] = ts
            continue
        m = re.search(r"begin stream ([0-9a-f]{8}):\d+", msg)
        if m:
            streams[m.group(1)] = ts
    return begins, ends, streams


def sshd_sessions():
    out = run(["ps", "-eo", "user:40=,pid=,lstart=,comm="])
    res = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) < 8:
            continue
        user, pid, comm = p[0], p[1], p[-1]
        if user == "root" or not comm.startswith("sshd") or not is_jualan(user):
            continue
        lstart = " ".join(p[2:-1])
        try:
            dt = datetime.datetime.strptime(lstart, "%a %b %d %H:%M:%S %Y")
            res[pid] = {"user": user, "start": dt.timestamp()}
        except Exception:
            pass
    return res


def sshd_auth_users():
    """Password Accepted dari journal sshd -> (epoch, user)."""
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
        m = re.search(r"Accepted password for (\S+) from", parts[1])
        if m and is_jualan(m.group(1)):
            events.append((ts, m.group(1)))
    return events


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
    begins, ends, streams = read_journal()
    procs = sshd_sessions()
    totals = socket_bytes(procs)

    used, stream_pid = set(), {}
    for sid, t in streams.items():
        cand = []
        for pid, info in procs.items():
            if pid in used:
                continue
            delta = t - info["start"]
            if -2 <= delta <= 10:
                cand.append((abs(delta), pid))
        if cand:
            cand.sort()
            pid = cand[0][1]
            used.add(pid)
            stream_pid[sid] = pid

    auth = sshd_auth_users()
    stream_user = {}
    for sid, t in streams.items():
        cand = []
        for at, user in auth:
            delta = t - at
            if -2 <= delta <= 10:
                cand.append((abs(delta), user))
        if cand:
            cand.sort()
            stream_user[sid] = cand[0][1]

    recs = load()
    for sid, t in begins.items():
        if sid in recs:
            continue
        pid = stream_pid.get(sid)
        recs[sid] = {
            "session": sid,
            "user": stream_user.get(sid) or (procs[pid]["user"] if pid else "?"),
            "start": t,
            "end": None,
            "up": 0,
            "down": 0,
            "status": "live",
        }

    for sid, r in recs.items():
        if r.get("user") in (None, "?") and sid in stream_user:
            r["user"] = stream_user[sid]
        pid = stream_pid.get(sid)
        if pid and r.get("status") == "live":
            b = totals[pid]
            r["up"] = b["up"]
            r["down"] = b["down"]
        if sid in ends:
            r["end"] = ends[sid]
            r["status"] = "done"

    save(recs)
    live = sum(1 for r in recs.values() if r.get("status") == "live")
    print("dnstt_sessions: %d sesi, %d live" % (len(recs), live))


if __name__ == "__main__":
    main()
