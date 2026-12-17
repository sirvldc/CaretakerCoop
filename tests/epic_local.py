"""Exercise the actual Rust bridge and relay worker against a simulated ordered EOS service."""

from pathlib import Path
import collections, queue, secrets, sys, threading, time, tempfile, os

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import epic_pipe as wire
import epic_session as session
import epic_sdk as sdk
import launcher as app

bridge = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else app.BRIDGE
world = secrets.token_hex(8)
key = secrets.token_hex(32)
ids = {i: secrets.token_hex(16) for i in range(1, 5)}
assert wire.parse(wire.invite(ids[1], world, key)) == (ids[1], world, key)
assert len(wire.socket_name(key)) == 32
for value in [
    "EOS1." + ids[1] + ".bad." + key,
    world + "-" + key,
    "EOS1." + ids[1] + "." + world + "." + key + "/",
]:
    try:
        wire.parse(value)
    except ValueError:
        pass
    else:
        raise AssertionError("Invalid invitation")
assert [
    sdk.c.sizeof(s)
    for s in (sdk.Init, sdk.Platform, sdk.Login, sdk.Sock, sdk.Receive, sdk.Send)
] == [72, 144, 24, 40, 32, 64]
if "--sdk" in sys.argv:
    r = sdk.Radio(root / ".local/eos-interface/runtime")
    r.initialize()
    print("PASS signed SDK", r.sdk.GetVersion(), "local startup")
    r.close()
channels = {p: queue.SimpleQueue() for p in ids.values()}
errors = []


class OrderedRadio:
    def __init__(self, id):
        self.id = id
        self.sent = self.full = 0
        self.opens = []
        self.closed = False
        self.limited = False
        self.delivery = collections.deque()
        self.until = 0.0

    def start(self, k, remote):
        assert k == key
        return self.id

    def send(self, dest, data):
        assert 0 < len(data) <= 1170
        self.sent += 1
        if self.sent % 17 == 0:
            self.full += 1
            return False
        if data[:1] == b"O":
            self.opens.append(data)
        if self.limited and dest == ids[2]:
            # Model one ordered 96 kB/s downstream, including game traffic.
            # Do not sleep here, other seats should make progress.
            self.until = max(time.monotonic(), self.until) + len(data) / 96000
            self.delivery.append((self.until, dest, data))
        else:
            channels[dest].put((self.id, data))
        return True

    def recv(self):
        try:
            return channels[self.id].get_nowait()
        except queue.Empty:
            return None

    def tick(self):
        while self.delivery and self.delivery[0][0] <= time.monotonic():
            _, dest, data = self.delivery.popleft()
            channels[dest].put((self.id, data))

    def close(self):
        self.closed = True


def wait(test, timeout=22):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if errors:
            raise errors[0]
        if test():
            return
        time.sleep(0.001 if "--timing" in sys.argv else 0.025)
    raise TimeoutError(test.__code__.co_firstlineno)


(root / ".local").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=root / ".local") as tmp:
    base = Path(tmp)
    if os.name == "nt":
        fake = {k: secrets.token_hex(16) for k in sdk.FIELDS}
        sdk.save_settings(base, fake)
        file = base / "client.dat"
        assert all(v.encode() not in file.read_bytes() for v in fake.values())
        assert sdk.settings(file) == sdk.validate(fake)
        print("PASS Windows encrypted settings round trip with dummy data")
    folders = {}
    ios = {}
    radios = {}
    threads = []
    original = bytes.fromhex("c1832a9e") + secrets.token_bytes(1200000)
    stop = threading.Event()

    def worker(i):
        try:
            session.run(
                bridge,
                None,
                i,
                None if i == 1 else ids[1],
                ios[i],
                folders[i],
                key,
                radios[i],
                stop,
                app.FLAGS,
                migrate=True,
            )
        except Exception as e:
            errors.append(e)

    def saves(i):
        return folders[i] / "Saved/SaveGames"

    def send(i, msg):
        target = ios[i] / "out.msg"
        wait(lambda: not target.exists())
        tmp = target.with_suffix(".tmp")
        tmp.write_text(msg, encoding="utf-8")
        tmp.replace(target)

    received = collections.defaultdict(list)

    def seen(i, msg):
        f = ios[i] / "in.msg"
        if f.exists():
            try:
                batch = f.read_text().splitlines()
                f.unlink()
            except (FileNotFoundError, PermissionError):
                return False
            received[i].extend(batch)
        return msg in received[i]

    try:
        for i in range(1, 5):
            n = app.profile_name(world, i)
            folders[i] = base / "CaretakerCoop" / n
            ios[i] = base / "io" / n
            ios[i].mkdir(parents=True)
            saves(i).mkdir(parents=True)
            if i == 1:
                (saves(i) / "CC_World.sav").write_bytes(original)
            radios[i] = OrderedRadio(ids[i])
            worker_thread = threading.Thread(target=worker, args=(i,))
            threads.append(worker_thread)
            worker_thread.start()
            if i == 1:
                wait(lambda: (ios[1] / "ready").exists())
        wait(lambda: all((ios[i] / "ready").exists() for i in folders))
        for i in folders:
            assert (saves(i) / "CC_World.sav").read_bytes() == original
            send(i, f"0|pos|7|1|2|3|{i}\n")
        for i in folders:
            for j in folders:
                if i != j:
                    wait(lambda: seen(i, f"{j}|pos|7|1|2|3|{j}"))
        send(2, "4|pinvd|10|copper\n0|doorpos|11|public\n")
        for i in (1, 3, 4):
            wait(lambda: seen(i, "2|doorpos|11|public"))
            assert seen(i, "2|pinvd|10|copper") == (i == 4)
        if "--timing" in sys.argv:
            import statistics

            samples = []
            for n in range(110):
                start = time.perf_counter()
                send(1, f"2|ping|{n+100}|{n}|Host\n")
                wait(lambda: seen(2, f"1|ping|{n+100}|{n}|Host"))
                send(2, f"1|pong|{n+100}|{n}|Crew\n")
                wait(lambda: seen(1, f"2|pong|{n+100}|{n}|Crew"))
                if n >= 10:
                    samples.append(1000 * (time.perf_counter() - start))
            print(
                f"PASS simulated relay 100 RTTs median {statistics.median(samples):.2f} ms p95 {sorted(samples)[94]:.2f} ms"
            )
        measure = "--checkpoint-timing" in sys.argv
        if measure:
            snapshot = original[:385383]
            radios[1].limited = True
        else:
            snapshot = original + secrets.token_bytes(26019)
        (saves(1) / "CC_Checkpoint.sav").write_bytes(snapshot)

        def copies_received():
            try:
                return all(
                    (ios[i] / "migration.sav").read_bytes() == snapshot
                    for i in (2, 3, 4)
                )
            except (FileNotFoundError, PermissionError):
                return False

        if measure:
            delays = []
            begin = time.monotonic()
            while not copies_received():
                assert time.monotonic() - begin < 25
                n = len(delays) + 600
                start = time.monotonic()
                send(1, f"2|ping|{n}|{n}|Host\n")
                wait(lambda: seen(2, f"1|ping|{n}|{n}|Host"))
                send(2, f"1|pong|{n}|{n}|Crew\n")
                wait(lambda: seen(1, f"2|pong|{n}|{n}|Crew"))
                delays.append(time.monotonic() - start)
                time.sleep(0.03)
            print(f"Checkpoint over 96 kB/s, {len(delays)} pings, worst RTT {max(delays)*1000:.1f} ms",flush=True)
            assert max(delays) < 0.5, "world transfer blocked gameplay"
        else:
            wait(copies_received, timeout=40)
        assert radios[1].full > 0
        assert all(not (d / "transition").exists() for d in ios.values())
        # Drop a guest's virtual stream and replay an old open packet after
        # reconnect. The new connection must survive the stale packet.
        old = radios[4].opens[-1]
        _, nonce, _ = wire.HEADER.unpack(old)
        channels[ids[4]].put((ids[1], wire.HEADER.pack(b"X", nonce, 0)))
        wait(lambda: radios[4].opens[-1] != old)
        channels[ids[1]].put((ids[4], old))
        send(4, "0|doorpos|12|after_reconnect\n")
        for i in (1, 2, 3):
            wait(lambda: seen(i, "4|doorpos|12|after_reconnect"))
        send(1, "0|doorpos|13|acknowledged\n")
        wait(lambda: seen(4, "1|doorpos|13|acknowledged"))
        assert len(radios[4].opens) == 2
        print(
            "PASS simulated stream reconnect, stale packet rejection and two-way traffic"
        )
        print(
            "PASS simulated EOS relay, four Rust processes, 12 routes, targeted inventory, checkpoint",
            len(snapshot),
            "bytes, retried",
            sum(r.full for r in radios.values()),
            "full-queue sends",
        )
        standby = ios[1] / "standby"
        wait(lambda: standby.exists() and standby.read_text() in ("2", "3", "4"))
        elected = int(standby.read_text())
        (ios[1] / "stop").touch()
        wait(lambda: all((ios[i] / "transition").exists() for i in [2, 3, 4]))
        plans = {i: app.transition(ios[i], i, world, key, True) for i in [2, 3, 4]}
        assert [i for i, p in plans.items() if p[0] == "promote"] == [elected]
        assert {p[1] for p in plans.values()} == {ids[elected]}
        assert len({p[2] for p in plans.values()}) == 1
        assert all(
            p[2] != key and p[3].read_bytes() == snapshot and p[4]
            for p in plans.values()
        )
        print(
            "PASS one relay promotion and two followers with matching new key, successor and checkpoint"
        )
    finally:
        stop.set()
        for t in threads:
            t.join(6)
    assert not errors, errors
    assert all(r.closed for r in radios.values())
