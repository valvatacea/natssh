#!/usr/bin/env python3
"""SlowDNS dispatcher: one tunnel, SSH or Xray (VMess/VLESS/Trojan).

Detection uses a non-consuming peek of the first bytes and forwards the
original bytes untouched to the selected loopback backend.
"""
import asyncio
import json
import os
import socket
from datetime import datetime, timezone
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
ENV_PATH = BASE_DIR / "slowdns.env"
LOG_PATH = BASE_DIR / "logs" / "slowdns_dispatch.jsonl"

PEEK_SIZE = 64
PEEK_TIMEOUT = 10.0

DEFAULTS = {
    "SLOWDNS_DISPATCH_LISTEN": "127.0.0.1:20022",
    "SLOWDNS_SSH_TARGET": "127.0.0.1:22",
    "SLOWDNS_VMESS_TARGET": "127.0.0.1:10001",
    "SLOWDNS_VLESS_TARGET": "127.0.0.1:10002",
    "SLOWDNS_TROJAN_TARGET": "127.0.0.1:10003",
}

PROTO_KEY = {
    "ssh": "SLOWDNS_SSH_TARGET",
    "vmess": "SLOWDNS_VMESS_TARGET",
    "vless": "SLOWDNS_VLESS_TARGET",
    "trojan": "SLOWDNS_TROJAN_TARGET",
}


def load_config():
    cfg = dict(DEFAULTS)
    if ENV_PATH.is_file():
        for raw in ENV_PATH.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            key = key.strip()
            if key in cfg:
                cfg[key] = value.strip().strip('"').strip("'")
    for key in cfg:
        override = os.environ.get(key)
        if override:
            cfg[key] = override.strip()
    return cfg


def split_target(value, key):
    host, sep, port = value.rpartition(":")
    if not sep or not host or not port.isdigit() or not 1 <= int(port) <= 65535:
        raise ValueError(f"{key}: format HOST:PORT tidak valid: {value!r}")
    return host, int(port)


def classify(head):
    if head.startswith(b"SSH-2.0-") or head.startswith(b"SSH-1.99-"):
        return "ssh"
    if len(head) >= 17 and head[0] == 0x01:
        return "vmess"

    crlf = head.find(b"\r\n")
    if crlf != -1 and 1 <= crlf <= 56:
        try:
            head[:crlf].decode("ascii")
            return "trojan"
        except UnicodeDecodeError:
            pass
    # TLS detected but protocol inside encrypted payload; dispatcher cannot peek further.
    # Manual backend mapping required if using TLS with VMess/VLESS/Trojan (e.g. fixed port per protocol).
    if len(head) >= 2 and head[0] == 0x16 and head[1] == 0x03:
        return "tls"
    return "unknown"


def write_log(proto, backend, src, error=None):
    record = {
        "ts": datetime.now(timezone.utc).isoformat(),
        "proto": proto,
        "backend": backend,
        "src": src,
    }
    if error:
        record["error"] = error
    try:
        LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
        with LOG_PATH.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record, separators=(",", ":")) + "\n")
    except OSError:
        pass


def peek_head(sock):
    sock.setblocking(True)
    sock.settimeout(PEEK_TIMEOUT)
    try:
        return sock.recv(PEEK_SIZE, socket.MSG_PEEK)
    finally:
        sock.setblocking(False)


async def pump(src, dst, direction="?"):
    first = True
    while True:
        chunk = await src.read(65536)
        if not chunk:
            break
        if first:
            try:
                with open("/root/natssh/slowdns/logs/dispatch_upstream.log", "ab") as lf:
                    lf.write(f"{direction} first chunk ({len(chunk)} bytes): {chunk[:64].hex()}\n".encode())
            except OSError:
                pass
            first = False
        dst.write(chunk)
        await dst.drain()


async def relay(down_reader, up_writer, up_reader, down_writer):
    tasks = [
        asyncio.create_task(pump(down_reader, up_writer, direction="client→upstream")),
        asyncio.create_task(pump(up_reader, down_writer, direction="upstream→client")),
    ]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


async def handle(client, addr, cfg):
    src = addr[0] if addr else "-"
    proto = "unknown"
    backend = "-"
    down_writer = up_writer = None
    try:
        head = await asyncio.wait_for(
            asyncio.to_thread(peek_head, client), PEEK_TIMEOUT + 0.5
        )
        if not head:
            return
        proto = classify(head)
        if proto == "unknown":
            with open("/root/natssh/slowdns/logs/dispatch_debug.log", "a") as df:
                df.write(f"DEBUG unknown head ({len(head)} bytes): {head[:64].hex()}\n")
            proto = "vmess"
        if proto not in PROTO_KEY:
            write_log(proto, backend, src)
            return

        target = cfg[PROTO_KEY[proto]]
        host, port = split_target(target, PROTO_KEY[proto])
        backend = target

        loop = asyncio.get_running_loop()
        reader = asyncio.StreamReader()
        protocol = asyncio.StreamReaderProtocol(reader)
        transport, protocol = await loop.connect_accepted_socket(
            lambda: protocol, client
        )
        down_writer = asyncio.StreamWriter(transport, protocol, reader, loop)

        up_reader, up_writer = await asyncio.open_connection(host, port)
        write_log(proto, backend, src)
        await relay(reader, up_writer, up_reader, down_writer)
    except Exception:
        write_log(proto, backend, src, error="dispatch_failed")
    finally:
        if down_writer is None:
            client.close()
        if up_writer is not None:
            up_writer.close()
        if down_writer is not None:
            down_writer.close()
        if up_writer is not None or down_writer is not None:
            await asyncio.gather(
                up_writer.wait_closed() if up_writer else asyncio.sleep(0),
                down_writer.wait_closed() if down_writer else asyncio.sleep(0),
                return_exceptions=True,
            )


async def serve(cfg):
    host, port = split_target(cfg["SLOWDNS_DISPATCH_LISTEN"], "SLOWDNS_DISPATCH_LISTEN")
    loop = asyncio.get_running_loop()
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((host, port))
    listener.listen(128)
    listener.setblocking(False)
    print(f"slowdns-dispatch listening on {host}:{port}", flush=True)
    try:
        while True:
            client, addr = await loop.sock_accept(listener)
            task = asyncio.create_task(handle(client, addr, cfg))
            task.add_done_callback(lambda t: t.exception() if not t.cancelled() else None)
    finally:
        listener.close()


def main():
    try:
        asyncio.run(serve(load_config()))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
