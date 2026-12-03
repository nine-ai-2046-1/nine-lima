#!/usr/bin/env python3
"""NIN-273 filtering relay — guest proxy path with SSRF fence.

Topology (all host loopback):

    guest 127.0.0.1:<port>  --ssh -R-->  relay 127.0.0.1:7891  --filter-->  Clash 127.0.0.1:<port>

Why: an HTTP proxy lets the client ask the PROXY to connect to any target.
Without a filter, a compromised guest could send
`CONNECT 127.0.0.1:443` / `GET http://10.x.x.x/` and use Clash on the host
as a pivot back into host loopback / LAN — reopening exactly the access that
`hostLoopback: false` closes (Decision: "only port 7890 is reachable, not
other host ports or the LAN").

The relay validates the request target and refuses anything that is not a
publicly-routable destination, then pipes bytes unchanged to Clash (Clash
keeps doing its own rule matching and dialing).

Usage: proxy-relay.py [listen_port] [upstream_port]   (defaults 7891, 7890)
"""
import ipaddress
import select
import socket
import sys
import threading
import time

LISTEN_PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 7891
UPSTREAM = ("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else 7890)

# Names that resolve (or are) loopback/private on the HOST.
BLOCKED_NAMES = {
    "localhost",
    "host.lima.internal",
    "ip6-localhost",
    "ip6-loopback",
}
BLOCKED_SUFFIXES = (".localhost", ".local", ".internal", ".lan", ".home", ".localdomain")
# Explicit networks that ipaddress may not flag on all Python versions.
EXTRA_BLOCKED = [
    ipaddress.ip_network(n)
    for n in (
        "100.64.0.0/10",   # CGNAT
        "192.0.0.0/24",    # IETF protocol assignments
        "198.18.0.0/15",   # benchmarking
        "198.51.100.0/24", # documentation
        "203.0.113.0/24",  # documentation
        "240.0.0.0/4",     # reserved
    )
]
# Clash "fake-ip" mode answers DNS with addresses in 198.18.0.0/15. Those are
# not real destinations: the relay pipes the original CONNECT hostname to
# Clash, which resolves and dials the real target itself. Blocking this range
# makes every fake-ip hostname unreachable (NIN-374), so a hostname whose
# resolutions are *all* in this range is allowed through to Clash; a literal
# request to a 198.18.x address, or a mixed/private answer, stays blocked.
FAKE_IP_NET = ipaddress.ip_network("198.18.0.0/15")


def log(msg: str) -> None:
    print(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} relay {msg}", flush=True)


def ip_blocked(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    if (
        ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_reserved
        or ip.is_unspecified
        or ip.is_multicast
    ):
        return True
    return any(ip in net for net in EXTRA_BLOCKED)


def host_allowed(host: str) -> bool:
    """True only for destinations that are publicly routable."""
    h = host.strip().strip("[]").lower().rstrip(".")
    if not h:
        return False
    if h in BLOCKED_NAMES or h.endswith(BLOCKED_SUFFIXES):
        return False
    try:
        parsed = ipaddress.ip_address(h)
    except ValueError:
        # Hostname: resolve on the host and require EVERY answer to be public.
        # Residual (documented in D-004): DNS rebinding between this lookup and
        # Clash's own dial — needs attacker-controlled DNS, accepted as Low.
        try:
            infos = socket.getaddrinfo(h, None, type=socket.SOCK_STREAM)
        except OSError:
            return False
        addrs = {info[4][0] for info in infos}
        if not addrs:
            return False
        # Clash fake-ip: every answer is in the fake range; Clash will resolve
        # the real name itself. Do not allow mixed answers (could hide a real
        # private/loopback target behind one fake-ip record).
        try:
            parsed_addrs = [ipaddress.ip_address(a) for a in addrs]
        except ValueError:
            return False
        if all(a in FAKE_IP_NET for a in parsed_addrs):
            return True
        return all(host_allowed(a) for a in addrs)
    return not ip_blocked(parsed)


def target_host(method: str, target: str) -> str | None:
    """Extract the destination host from a request line, or None to reject."""
    if method == "CONNECT":
        # host:port | [v6]:port | host
        if target.startswith("["):
            return target[1:].split("]", 1)[0]
        if target.count(":") == 1:
            return target.rsplit(":", 1)[0]
        return target
    if "://" in target:
        authority = target.split("://", 1)[1]
        authority = authority.split("/", 1)[0].split("?", 1)[0]
        if "@" in authority:
            authority = authority.rsplit("@", 1)[1]
        if authority.startswith("["):
            return authority[1:].split("]", 1)[0]
        if authority.count(":") == 1:
            return authority.rsplit(":", 1)[0]
        return authority
    return None


def request_allowed(first_line: bytes) -> bool:
    try:
        parts = first_line.decode("latin-1").split()
    except Exception:
        return False
    if len(parts) < 2:
        return False
    method, target = parts[0].upper(), parts[1]
    if method not in (
        "CONNECT", "GET", "POST", "PUT", "HEAD",
        "DELETE", "OPTIONS", "PATCH", "TRACE",
    ):
        return False
    host = target_host(method, target)
    if host is None:
        return False
    return host_allowed(host)


def pipe(a: socket.socket, b: socket.socket, idle: float = 900.0) -> None:
    sockets = [a, b]
    while True:
        readable, _, exceptional = select.select(sockets, [], sockets, idle)
        if exceptional or not readable:
            return
        for s in readable:
            data = s.recv(65536)
            if not data:
                return
            (b if s is a else a).sendall(data)


def handle(client: socket.socket, addr) -> None:
    try:
        client.settimeout(20)
        buf = b""
        while b"\r\n" not in buf:
            chunk = client.recv(4096)
            if not chunk:
                return
            buf += chunk
            if len(buf) > 65536:
                return
        first = buf.split(b"\r\n", 1)[0]
        if not request_allowed(first):
            log(f"REJECT from {addr[0]}: {first[:200]!r}")
            client.sendall(
                b"HTTP/1.1 403 Forbidden\r\n"
                b"Content-Length: 13\r\n"
                b"Connection: close\r\n"
                b"X-NIN273: relay\r\n\r\n"
                b"403 Forbidden"
            )
            return
        upstream = socket.create_connection(UPSTREAM, timeout=10)
        try:
            upstream.sendall(buf)
            client.settimeout(None)
            upstream.settimeout(None)
            pipe(client, upstream)
        finally:
            upstream.close()
    except Exception as exc:  # noqa: BLE001 — log and drop, never crash the listener
        log(f"error from {addr[0]}: {exc!r}")
    finally:
        try:
            client.close()
        except OSError:
            pass


def main() -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", LISTEN_PORT))
    srv.listen(128)
    log(f"listening on 127.0.0.1:{LISTEN_PORT} -> upstream {UPSTREAM[0]}:{UPSTREAM[1]}")
    while True:
        client, addr = srv.accept()
        threading.Thread(target=handle, args=(client, addr), daemon=True).start()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
