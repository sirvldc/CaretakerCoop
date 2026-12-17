"""Carry the Rust bridge's encrypted TCP stream through ordered EOS P2P packets.

Each stream has a random nonce. A reconnect always creates a fresh Noise
handshake. No game data is interpreted by the packet transport.
"""

import hmac, re, secrets, socket, struct, time
from collections import deque
from dataclasses import dataclass, field

HEADER = struct.Struct("!cQI")
PAYLOAD = 1170 - HEADER.size
MAX_BACKLOG = 4 * 1024 * 1024


def socket_name(key):
    return (
        "CC"
        + hmac.digest(
            bytes.fromhex(key), b"CaretakerCoop EOS socket v1", "sha256"
        ).hex()[:30]
    )


def invite(puid, world, key):
    result = f"EOS1.{puid}.{world}.{key}"
    parse(result)
    return result


def parse(text):
    m = re.fullmatch(
        r"EOS1\.([0-9a-f]{32})\.([0-9a-f]{16})\.([0-9a-f]{64})", text.strip()
    )
    if not m:
        raise ValueError("Paste the complete Epic invitation.")
    return m.groups()


@dataclass
class Stream:
    conn: socket.socket | None
    nonce: int
    tx: int = 0
    rx: int = 0
    waiting: bytes = b""
    output: bytearray = field(default_factory=bytearray)
    last: float = field(default_factory=time.monotonic)
    closing: bool = False
    open_at: float = 0


class Pipe:
    def __init__(self, radio, local, host_id=None):
        if local[0] != "127.0.0.1":
            raise ValueError("The bridge must use loopback")
        self.radio, self.local, self.host = radio, local, host_id
        self.links = {}
        self.old = deque(maxlen=256)
        self.listener = None
        if host_id:
            self.listener = socket.socket()
            self.listener.bind(local)
            self.local = self.listener.getsockname()
            self.listener.listen(1)
            self.listener.setblocking(False)

    def attach(self, peer, conn, nonce):
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        conn.setblocking(False)
        s = Stream(conn, nonce)
        self.links[peer] = s
        return s

    def drop(self, peer, notify=True):
        s = self.links.pop(peer, None)
        if s:
            if s.conn is not None:
                s.conn.close()
            self.old.append((peer, s.nonce))
            if notify:
                self.radio.send(peer, HEADER.pack(b"X", s.nonce, s.tx))

    def receive(self, peer, data):
        if self.host and peer != self.host:
            return
        if not HEADER.size <= len(data) <= 1170:
            return
        kind, nonce, seq = HEADER.unpack_from(data)
        if not nonce or (peer, nonce) in self.old:
            return
        s = self.links.get(peer)
        if kind == b"O" and not self.host and not seq and len(data) == HEADER.size:
            if s and s.nonce == nonce:
                return
            if s:
                self.drop(peer, False)
                # The guest can reopen before the host's old local TCP
                # reader has delivered Closed. Buffer only this new stream's
                # handshake while Rust retires the previous seat.
                self.links[peer] = Stream(None, nonce, open_at=time.monotonic() + 0.075)
                return
            if len(self.links) >= 3:
                return
            try:
                conn = socket.create_connection(self.local, timeout=0.15)
            except OSError:
                self.radio.send(peer, HEADER.pack(b"X", nonce, 0))
                return
            self.attach(peer, conn, nonce)
            return
        if not s or nonce != s.nonce:
            return
        if kind == b"X":
            s.closing = True
            return
        if kind != b"D" or seq != s.rx or len(s.output) + len(data) > MAX_BACKLOG:
            self.drop(peer)
            return
        s.rx += 1
        s.last = time.monotonic()
        s.output.extend(data[HEADER.size :])

    def step(self):
        self.radio.tick()
        if self.listener and self.host not in self.links:
            try:
                conn, _ = self.listener.accept()
            except BlockingIOError:
                pass
            else:
                s = self.attach(self.host, conn, secrets.randbits(64) or 1)
                s.waiting = HEADER.pack(b"O", s.nonce, 0)
        for _ in range(256):
            event = self.radio.recv()
            if event is None:
                break
            self.receive(*event)
        for peer, s in list(self.links.items()):
            if time.monotonic() - s.last > 20:
                self.drop(peer)
                continue
            try:
                if s.conn is None:
                    if s.closing:
                        self.drop(peer, False)
                        continue
                    if time.monotonic() < s.open_at:
                        continue
                    s.conn = socket.create_connection(self.local, timeout=0.15)
                    s.conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    s.conn.setblocking(False)
                if s.output:
                    written = s.conn.send(s.output)
                    del s.output[:written]
                if s.closing:
                    if not s.output:
                        self.drop(peer, False)
                    continue
                for _ in range(24):
                    if not s.waiting:
                        data = s.conn.recv(PAYLOAD)
                        if not data:
                            self.drop(peer)
                            break
                        s.waiting = HEADER.pack(b"D", s.nonce, s.tx) + data
                        s.tx += 1
                    if not self.radio.send(peer, s.waiting):
                        break
                    s.waiting = b""
            except BlockingIOError:
                pass
            except (ConnectionError, OSError):
                self.drop(peer)

    def close(self):
        if self.listener:
            self.listener.close()
        for peer in list(self.links):
            self.drop(peer, False)
