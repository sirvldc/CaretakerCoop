"""Opt-in live EOS test. Windows host, Ubuntu WSL guest, two real Rust bridges.
The local pipe carries guest SDK calls only. All host/guest traffic goes via EOS.
"""

import base64, json, os, queue, secrets, subprocess, sys, tempfile, threading, time
from pathlib import Path
from collections import deque

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import epic_sdk as sdk
import epic_pipe as wire


def ubuntu():
    # Keep the RPC channel separate from native SDK diagnostics.
    out = os.fdopen(os.dup(1), "w", encoding="ascii")
    os.dup2(2, 1)

    def respond(value):
        print(json.dumps(value), file=out, flush=True)

    r = sdk.Radio(root / ".local/eos-interface/runtime")
    try:
        config, key, host, title, world, discover, isolation, direct = json.loads(input())
        r.allow_direct = direct
        uid = r.start(key, host, client=sdk.validate(config))
        if isolation:
            import epic_rooms

            bucket, allowed = isolation
            assert epic_rooms.USER.fullmatch(allowed)
            epic_rooms.BUCKET = bucket.encode("ascii")
            r.allowed = allowed
        if title:
            r.publish(title, world, key, root / ".local")
        if discover:
            import epic_rooms

            directory = epic_rooms.Directory(r)
            for attempt in range(5):
                if any(row[:2] == [discover, host] for row in directory.find()):
                    break
                time.sleep(2)
            else:
                raise RuntimeError("Promoted host was not listed")
        respond(uid)
        for line in sys.stdin:
            frames = json.loads(line)
            if frames is None:
                break
            r.tick()
            sent = 0
            for dest, f in frames:
                if not r.send(dest, base64.b64decode(f)):
                    break
                sent += 1
            reply = []
            for _ in range(256):
                pkt = r.recv()
                if pkt is None:
                    break
                if host is None or pkt[0] == host:
                    reply.append([pkt[0], base64.b64encode(pkt[1]).decode()])
            respond([sent, reply, list(r.relay_peers), list(r.direct_peers)])
    finally:
        r.close()


class LinuxRadio:
    isolation = None
    allow_direct = False

    def __init__(self, client=None, title="", world=None, discover=""):
        self.discover = discover
        self.client, self.title, self.world = client, title, world
        self.out = []
        self.received = deque()
        self.relay_peers = set()
        self.direct_peers = set()
        self.responses = queue.Queue()
        self.proc = None
        self.opens = 0
        self.cut = threading.Event()

    def request(self, arg, timeout=12):
        self.proc.stdin.write(json.dumps(arg).encode() + b"\n")
        self.proc.stdin.flush()
        result = self.responses.get(timeout=timeout)
        if not result:
            raise RuntimeError("Ubuntu EOS worker exited")
        return json.loads(result)

    def start(self, key, remote):
        self.host = remote
        import launcher

        cfg = self.client or sdk.settings(launcher.PROFILES / "Epic/client.dat")
        self.proc = subprocess.Popen(
            [
                "wsl.exe",
                "-d",
                "Ubuntu",
                "--exec",
                "python3",
                "-B",
                "-u",
                "tests/epic_live.py",
                "--linux-worker",
            ],
            cwd=root,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )

        def read():
            for line in self.proc.stdout:
                self.responses.put(line)
            self.responses.put(None)

        threading.Thread(target=read, daemon=True).start()
        self.uid = self.request(
            [
                dict(zip(sdk.FIELDS, [v.decode() for v in cfg])),
                key,
                remote,
                self.title,
                self.world,
                self.discover,
                self.isolation,
                self.allow_direct,
            ],
            155,
        )
        if not isinstance(self.uid, str) or len(self.uid) != 32 or self.uid == remote:
            raise RuntimeError("Two different Epic product users required")
        print("PASS Ubuntu Epic login", flush=True)
        return self.uid

    def tick(self):
        n, frames, connected, direct = self.request(self.out)
        del self.out[:n]
        self.relay_peers = set(connected)
        self.direct_peers = set(direct)
        for peer, f in frames:
            self.received.append((peer, base64.b64decode(f)))
        if self.cut.is_set():
            self.cut.clear()
            self.received.append((self.host, wire.HEADER.pack(b"X", self.nonce, 0)))

    def send(self, peer, data):
        assert self.host is None or peer == self.host
        if len(self.out) >= 48:
            return False
        if data[:1] == b"O":
            _, self.nonce, _ = wire.HEADER.unpack(data)
            self.opens += 1
        self.out.append([peer, base64.b64encode(data).decode()])
        return True

    def recv(self):
        if self.received:
            return self.received.popleft()

    def close(self):
        if not self.proc:
            return
        try:
            self.proc.stdin.close()
        except BrokenPipeError:
            pass
        try:
            self.proc.wait(10)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            self.proc.wait()


def run(base):
    world, key = secrets.token_hex(8), secrets.token_hex(32)
    stop = threading.Event()
    host = sdk.Radio(app.PROFILES / "Epic")
    linux = LinuxRadio()
    host.allow_direct = linux.allow_direct = "--direct" in sys.argv
    errors = []
    threads = []
    folders = {}
    ios = {}

    def wait(fn, timeout=45):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            if errors:
                raise errors[0]
            if fn():
                return
            time.sleep(0.001 if timeout == 5 else 0.025)
        print(
            "Relay status",
            bool(host.relay_peers),
            bool(linux.relay_peers),
            "opens",
            linux.opens,
        )
        raise TimeoutError(fn.__code__.co_firstlineno)

    def start(slot, radio, remote):
        def work():
            try:
                session.run(
                    app.BRIDGE,
                    None,
                    slot,
                    remote,
                    ios[slot],
                    folders[slot],
                    key,
                    radio,
                    stop,
                    app.FLAGS,
                    migrate=True,
                )
            except Exception as exc:
                errors.append(exc)

        t = threading.Thread(target=work, daemon=True)
        t.start()
        threads.append(t)

    def send(i, msg):
        p = ios[i] / "out.msg"
        wait(lambda: not p.exists())
        tmp = p.with_suffix(".tmp")
        tmp.write_text(msg + "\n")
        tmp.replace(p)

    def seen(i, msg):
        p = ios[i] / "in.msg"
        if not p.exists():
            return False
        try:
            lines = p.read_text().splitlines()
            p.unlink()
        except (PermissionError, FileNotFoundError):
            return False
        return msg in lines

    app.DATA = base
    app.PROFILES = base / "CaretakerCoop"
    seed = base / "seed.sav"
    seed.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(262144))
    for i in [1, 2]:
        folders[i], ios[i] = app.prepare(
            base / "Win64", i, world, seed if i == 1 else None
        )
    app.PROFILES = real_profiles
    try:
        start(1, host, None)
        wait(lambda: (ios[1] / "ready").exists(), 120)
        uid = (ios[1] / "epic.user").read_text()
        print("PASS Windows host registered", flush=True)
        remote, w, k = wire.parse(wire.invite(uid, world, key))
        assert w == world and k == key
        start(2, linux, remote)
        wait(lambda: (ios[2] / "ready").exists(), 140)
        wait(lambda: (linux.uid in host.relay_peers and uid in linux.relay_peers)
             or (host.allow_direct and linux.uid in host.direct_peers and uid in linux.direct_peers))
        route = "direct" if linux.uid in host.direct_peers else "relayed"
        assert (
            folders[2] / "Saved/SaveGames/CC_World.sav"
        ).read_bytes() == seed.read_bytes()
        print(
            f"PASS both SDKs confirmed {route} connection, initial world matched",
            flush=True,
        )
        import statistics
        samples = []
        for n in range(25):
            start_time = time.perf_counter()
            send(2, f"1|ping|{100+n}|{n}|Guest")
            wait(lambda: seen(1, f"2|ping|{100+n}|{n}|Guest"), 5)
            send(1, f"2|pong|{110+n}|{n}|Host")
            wait(lambda: seen(2, f"1|pong|{110+n}|{n}|Host"), 5)
            if n >= 5:
                samples.append(1000 * (time.perf_counter() - start_time))
        print(f"EOS {route} 20 RTTs median {statistics.median(samples):.1f} ms p95 {sorted(samples)[18]:.1f} ms", flush=True)
        send(2, "1|pinvd|10|copper")
        wait(lambda: seen(1, "2|pinvd|10|copper"))
        send(1, "0|pos|7|1|2|3|4")
        wait(lambda: seen(2, "1|pos|7|1|2|3|4"))
        print("PASS live two-way routing", flush=True)
        checkpoint = seed.read_bytes() + secrets.token_bytes(940000)
        (folders[1] / "Saved/SaveGames/CC_Checkpoint.sav").write_bytes(checkpoint)
        wait(lambda: (ios[2] / "migration.sav").read_bytes() == checkpoint, 90)
        print("PASS verified live checkpoint", len(checkpoint), "bytes", flush=True)
        old = linux.opens
        linux.cut.set()
        wait(lambda: linux.opens > old)
        send(2, "0|doorpos|12|after_reconnect")
        wait(lambda: seen(1, "2|doorpos|12|after_reconnect"))
        send(1, "0|doorpos|13|ack")
        wait(lambda: seen(2, "1|doorpos|13|ack"))
        print("PASS reconnect after forced stream close", flush=True)
        wait(
            lambda: (ios[1] / "standby").is_file()
            and (ios[1] / "standby").read_text() == "2"
        )
        time.sleep(1.2)
        (ios[1] / "stop").touch()
        wait(lambda: (ios[2] / "transition").is_file())
        role, target, rotated, src, planned = app.transition(
            ios[2], 2, world, key, True
        )
        assert (
            role == "promote"
            and target == linux.uid
            and rotated != key
            and src.read_bytes() == checkpoint
            and planned
        )
        print(
            "PASS graceful EOS host departure, verified promotion and rotated key",
            flush=True,
        )
    finally:
        stop.set()
        for t in threads:
            t.join(20)
    if errors:
        raise errors[0]
    assert all(not t.is_alive() for t in threads)


if __name__ == "__main__":
    if sys.argv[1:] == ["--linux-worker"] and sys.platform == "linux":
        ubuntu()
    elif sys.argv[1:] in (["--live"], ["--live", "--direct"]) and os.name == "nt":
        import launcher as app
        import epic_session as session

        real_profiles = app.PROFILES
        with tempfile.TemporaryDirectory(dir=root / ".local") as tmp:
            run(Path(tmp))
    else:
        raise SystemExit("Use --live on Windows with the configured test deployment")
