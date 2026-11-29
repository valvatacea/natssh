#!/usr/bin/env python3
"""Tampilkan rekap sesi DNSTT dari logs/dnstt_sessions.jsonl."""
import datetime
import json
import os
import time

os.environ["TZ"] = "Asia/Jakarta"
try:
    time.tzset()
except Exception:
    pass

BASE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(BASE, "logs", "dnstt_sessions.jsonl")


def is_jualan(user):
    try:
        for line in open("/etc/passwd"):
            p = line.split(":")
            if p[0] == user:
                return p[6].strip() == "/bin/false"
    except OSError:
        pass
    return False


def mb(n):
    if not n:
        return "-"
    return "%.1f" % (n / 1048576.0)


def main():
    rows = []
    try:
        with open(STATE) as f:
            for line in f:
                rows.append(json.loads(line))
    except (OSError, ValueError):
        pass

    # Sesi tanpa auth (preauth timeout) ditampilkan sebagai informasi ringkas saja
    rows = [r for r in rows if r.get("user") not in (None, "?") and is_jualan(r["user"])]
    if not rows:
        print("Belum ada sesi DNSTT yang berhasil login.")
        return

    groups = {}
    for r in rows:
        groups.setdefault(r.get("user", "?"), []).append(r)

    for user, items in sorted(groups.items()):
        print("%s (DNSTT)" % user)
        live = 0
        lu = ld = 0
        for i, r in enumerate(items[-8:], 1):
            start = datetime.datetime.fromtimestamp(r["start"]).strftime("%H:%M")
            if r.get("status") == "live" and not r.get("end"):
                dur = int(time.time() - r["start"])
                status = "LIVE"
                live += 1
                lu += r.get("up", 0)
                ld += r.get("down", 0)
            else:
                end = r.get("end") or r["start"]
                dur = int(end - r["start"])
                status = datetime.datetime.fromtimestamp(end).strftime("%H:%M") if r.get("end") else "-"
            m, s = divmod(max(dur, 0), 60)
            print("  %d) %s %dm%02ds %s↑ %s↓ %s" % (
                i, start, m, s, mb(r.get("up")), mb(r.get("down")), status))
        print("  rekap: %d live · %d sesi · %s↑%s↓ MB" % (
            live, len(items), "%.1f" % (lu / 1048576.0), "%.1f" % (ld / 1048576.0)))


if __name__ == "__main__":
    main()
