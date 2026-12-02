#!/usr/bin/env python3
"""TEST FIXTURE for NIN-273 — stands in for Clash on hosts that don't have it.

NOT for production use. A minimal logging HTTP proxy supporting:
  - absolute-form requests:  GET http://host/path HTTP/1.1   (apt, plain http)
  - CONNECT tunnels:         CONNECT host:443 HTTP/1.1       (npm, pip, https curl)
Every target is logged to stdout so a proof run can show exactly what
went through the proxy (and what never went direct).

Usage: dev-proxy-fixture.py [listen_port]     (default 7890)
"""
import select
import socket
import sys
import threading

LISTEN_PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 7890
IDLE_TIMEOUT = 120.0


def log(msg: str) -> None:
    print(f"FIXTURE {msg}", flush=True)


def pipe(a: socket.socket, b: socket.socket) -> None:
    sockets = [a, b]
    while True:
        readable, _, exceptional = select.select(sockets, [], sockets, IDLE_TIMEOUT)
        if exceptional or not readable:
            return
        for s in readable:
            data = s.recv(65536)
            if not data:
                return
            (b if s is a else a).sendall(data)


def handle(client: socket.socket, addr) -> None:
    try:
        client.settimeout(30)
        buf = b""
        while b"\r\n" not in buf:
            chunk = client.recv(4096)
            if not chunk:
                return
            buf += chunk
            if len(buf) > 65536:
                return
        head, rest = buf.split(b"\r\n", 1)
        parts = head.decode("latin-1").split()
        if len(parts) < 2:
            client.sendall(b"HTTP/1.1400 Bad Request\r\nContent-Length: 0\r\n\r\n")
            return
        method, target = parts[0].upper(), parts[1]

        if method == "CONNECT":
            host, _, port = target.rpartition(":")
            host = host.strip("[]")
            port = int(port) if port.isdigit() else 443
            log(f"CONNECT {host}:{port} from {addr[0]}")
            upstream = socket.create_connection((host, port), timeout=15)
            try:
                client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                # `rest` holds the CONNECT request's own headers — they must
                # NOT go to the upstream TLS server. Only bytes AFTER the
                # header terminator (rare pipelined ClientHello) are early
                # data worth forwarding.
                idx = rest.find(b"\r\n\r\n")
                early = rest[idx + 4:] if idx >= 0 else b""
                if early:
                    upstream.sendall(early)
                pipe(client, upstream)
            finally:
                upstream.close()
            return

        if "://" not in target:
            client.sendall(b"HTTP/1.1400 Bad Request\r\nContent-Length: 0\r\n\r\n")
            return

        # absolute-form http://host[:port]/path → origin-form to host:80
        _, after = target.split("://", 1)
        hostport, _, path = after.partition("/")
        host, _, port = hostport.partition(":")
        if not host:
            client.sendall(b"HTTP/1.1400 Bad Request\r\nContent-Length: 0\r\n\r\n")
            return
        dport = int(port) if port.isdigit() else 80
        log(f"{method} http://{hostport}/{path} from {addr[0]}")
        upstream = socket.create_connection((host, dport), timeout=15)
        try:
            lines = rest.split(b"\r\n") if rest else []
            # rebuild head: origin-form request line, strip hop-by-hop headers
            first = f"{method} /{path} HTTP/1.1".encode("latin-1")
            kept = [
                ln for ln in lines
                if ln and not ln.lower().startswith(b"proxy-connection:")
            ]
            kept.append(b"Connection: close")
            upstream.sendall(first + b"\r\n" + b"\r\n".join(kept) + b"\r\n\r\n")
            pipe(client, upstream)
        finally:
            upstream.close()
    except Exception as exc:  # noqa: BLE001 — fixture must never die
        log(f"error from {addr[0]}: {exc!r}")
        try:
            client.sendall(b"HTTP/1.1502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
        except OSError:
            pass
    finally:
        try:
            client.close()
        except OSError:
            pass


def main() -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", LISTEN_PORT))
    srv.listen(64)
    log(f"listening on 127.0.0.1:{LISTEN_PORT} (TEST FIXTURE, not Clash)")
    while True:
        client, addr = srv.accept()
        # Log EVERY accepted connection (not just HTTP requests): a bare
        # TCP probe (nc -z style auto-detect) connects without sending a
        # request line — without this line such probes would be invisible,
        # weakening the NIN-273 no-detect proof (zero connections = no probe).
        log(f"connection from {addr[0]}:{addr[1]}")
        threading.Thread(target=handle, args=(client, addr), daemon=True).start()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
