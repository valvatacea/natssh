#!/usr/bin/env python3
"""Ringkasan log SlowDNS dispatcher (SSH vs Xray) + 10 koneksi terakhir."""
import json
from collections import Counter
from pathlib import Path

LOG = Path(__file__).resolve().parent / "slowdns" / "logs" / "slowdns_dispatch.jsonl"
LIMIT = 10
XRAY = ("vmess", "vless", "trojan")


def main():
    if not LOG.is_file():
        print("Belum ada log dispatcher.")
        return

    rows = []
    for line in LOG.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            record = json.loads(line)
        except (ValueError, TypeError):
            continue
        if isinstance(record, dict):
            rows.append(record)

    if not rows:
        print("Log dispatcher masih kosong.")
        return

    counts = Counter(str(row.get("proto", "unknown")) for row in rows)
    ssh = counts.get("ssh", 0)
    xray = sum(counts.get(proto, 0) for proto in XRAY)
    rejected = counts.get("tls", 0) + counts.get("unknown", 0)

    print(f"Total koneksi : {len(rows)}")
    print(f"SSH           : {ssh}")
    print(f"Xray          : {xray} (VMess {counts.get('vmess', 0)}, "
          f"VLESS {counts.get('vless', 0)}, Trojan {counts.get('trojan', 0)})")
    print(f"Ditolak       : {rejected} (TLS {counts.get('tls', 0)}, "
          f"unknown {counts.get('unknown', 0)})")
    print("")
    print(f"--- {LIMIT} TERAKHIR ---")
    print(f"{'WAKTU (UTC)':<26} {'PROTO':<8} {'BACKEND':<22} SRC")
    for row in rows[-LIMIT:]:
        ts = str(row.get("ts", "-"))[:19].replace("T", " ")
        proto = str(row.get("proto", "-"))
        backend = str(row.get("backend", "-"))
        src = str(row.get("src", "-"))
        print(f"{ts:<26} {proto:<8} {backend:<22} {src}")


if __name__ == "__main__":
    main()
