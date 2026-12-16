"""Feed a recorded host stream to a real isolated guest over the release bridge."""

import collections, math, os, secrets, socket, subprocess, sys, tempfile, time
from pathlib import Path

src, target, save = map(Path, sys.argv[1:4])
binary = Path("target/release/caretaker-coop.exe").resolve()
base = Path(tempfile.mkdtemp(dir=".local", prefix="replay-")).resolve()
print(base, flush=True)
io = target / "ue4ss/Mods/CaretakerCoop/io/test2"
formation = "--formation" in sys.argv
guest = base / "CaretakerCoop/test2"
live = Path(os.environ["USERPROFILE"]) / "AppData/Local/CaretakerCoop/test2"
if not (live / "Saved/SaveGames/CC_World.sav").read_bytes() == save.read_bytes():
    raise ValueError("Load a matching copy in the isolated guest profile first")
host = base / "CaretakerCoop/test1"
hostio = base / "io/test1"
(host / "Saved/SaveGames").mkdir(parents=True)
(host / "Saved/SaveGames/CC_World.sav").write_bytes(save.read_bytes())
key = secrets.token_hex(32)
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    endpoint = "127.0.0.1:" + str(sock.getsockname()[1])
stats = collections.Counter()
pose = None


def drain():
    global pose
    msg = hostio / "in.msg"
    for child in children:
        if child.poll() is not None:
            raise RuntimeError(f"Bridge stopped. See {base}")
    for attempt in range(25):
        try:
            lines = msg.read_text(encoding="utf-8").splitlines()
            msg.unlink()
            break
        except FileNotFoundError:
            return
        except PermissionError:
            if attempt == 24:
                raise
            time.sleep(0.01)
    for line in lines:
        parts = line.split("|")
        stats[parts[1]] += 1
        if parts[:2] == ["2", "pos"]:
            pose = (*map(float, parts[3:7]), parts[7])


def stage_crew():
    start = time.monotonic()
    tick = 0
    phase = 0
    status = io / "game.status"
    seat4 = base / "io/test4"
    while time.monotonic() - start < 65 and not (base / "finish").exists():
        drain()
        if pose is None:
            time.sleep(0.05)
            continue
        x, y, z, yaw, deck = pose
        a = math.radians(yaw)
        t = time.monotonic() - start
        if status.is_file():
            try:
                active = status.read_text().strip()
            except PermissionError:
                active = ""
            if phase == 0 and active == "1,3,4|" and t >= 12:
                (seat4 / "stop").touch()
                assert children[-1].wait(timeout=4) == 0
                children.pop()
                phase = 1
                print(
                    "Three peers visible in guest status. Stopped seat 4.", flush=True
                )
            elif phase == 1 and active == "1,3|" and t >= 26:
                for f in ("stop", "ready", "out.msg", "in.msg"):
                    (seat4 / f).unlink(missing_ok=True)
                with (base / "rejoin.log").open("wb") as stream:
                    children.append(
                        subprocess.Popen(
                            [
                                binary,
                                "4",
                                endpoint,
                                seat4,
                                base / "CaretakerCoop/test4",
                            ],
                            env={**os.environ, "CC_KEY": key},
                            stdout=stream,
                            stderr=stream,
                        )
                    )
                phase = 2
                print("Seat 4 removed. Starting fresh bridge for seat 4.", flush=True)
            elif phase == 2 and active == "1,3,4|" and (seat4 / "ready").exists():
                phase = 3
                print("PASS guest reports all three peers after rejoin", flush=True)
        tick += 1
        for seat, side in [(1, 0), (3, -110), (4, 110)]:
            if seat == 4 and phase == 1:
                continue
            folder = hostio if seat == 1 else base / "io" / f"test{seat}"
            out = folder / "out.msg"
            if out.exists():
                continue
            across = side + 30 * math.sin(1.7 * t)
            ahead = 210 if seat == 1 else 170
            px = x + ahead * math.cos(a) - across * math.sin(a)
            py = y + ahead * math.sin(a) + across * math.cos(a)
            data = f"2|pos|{tick}|{px:.1f}|{py:.1f}|{z:.1f}|{yaw+180:.1f}|{deck}\n"
            data += f"2|anim|{tick}|0|{-51*math.cos(1.7*t):.1f}|0|-|0\n"
            tmp = folder / "out.tmp"
            tmp.write_text(data, encoding="utf-8")
            tmp.replace(out)
        time.sleep(0.055)
    if tick < 5:
        raise RuntimeError("No guest position")
    if phase != 3:
        raise RuntimeError(f"Rejoin failed during phase {phase}")
    print("Formation ticks", tick, "last guest position", pose)


children = []
try:
    peers = [(1, hostio, host), (2, io, guest)]
    if formation:
        peers.extend(
            (n, base / "io" / f"test{n}", base / "CaretakerCoop" / f"test{n}")
            for n in (3, 4)
        )
    for i, channel, profile in peers:
        channel.mkdir(parents=True, exist_ok=True)
        for f in ("stop", "ready", "out.msg", "in.msg", "game.status"):
            (channel / f).unlink(missing_ok=True)
        with (base / f"node{i}.log").open("wb") as stream:
            child = subprocess.Popen(
                [binary, str(i), endpoint, channel, profile],
                env={**os.environ, "CC_KEY": key},
                stdout=stream,
                stderr=stream,
            )
        children.append(child)
        for _ in range(160):
            if (channel / "ready").exists():
                break
            if child.poll() is not None:
                raise RuntimeError("bridge failed")
            time.sleep(0.05)
        else:
            raise TimeoutError("no checkpoint")
    (base / "online").touch()
    if formation:
        stage_crew()
        sys.exit(0)
    events = []
    for line in src.read_text(encoding="utf-8").splitlines():
        t, slot, payload = line.split("|", 2)
        if slot == "1" and not payload.startswith(("joined|", "left|")):
            events.append((float(t), payload))
    for _ in range(6000):
        drain()
        if stats["pos"] or (base / "finish").exists():
            break
        time.sleep(0.1)
    if not stats["pos"]:
        raise TimeoutError("no guest game")
    t0 = time.monotonic()
    cursor = 0
    while cursor < len(events) and not (base / "finish").exists():
        drain()
        f = hostio / "out.msg"
        if not f.exists():
            lines = []
            while cursor < len(events) and events[cursor][0] <= time.monotonic() - t0:
                lines.append("2|" + events[cursor][1] + "\n")
                cursor += 1
            if lines:
                f.with_suffix(".tmp").write_text("".join(lines), encoding="utf-8")
                f.with_suffix(".tmp").replace(f)
        time.sleep(0.015)
        (base / "results.txt").write_text(str((cursor, stats)))
    print("Replayed", cursor, "frames. Guest returned", stats)
    time.sleep(6)
finally:
    for child in children:
        if child.poll() is None:
            child.terminate()
        child.wait()
