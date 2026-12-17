"""Opt-in live desktop check. Requires Steam, WSL and a disposable test1 checkpoint.
Use --desktop. Click Join and choose the named QA room. Touch loss then finish
inside the printed test directory to exercise promotion and stop the test.
"""

import collections, math, os, secrets, shutil, subprocess, sys, tempfile, threading, time
from pathlib import Path
from epic_live import LinuxRadio, root
import launcher as app
import epic_sdk as sdk
import epic_session as session
import epic_rooms as rooms

sdk.bundled = lambda: root / "dist/CaretakerCoop/player.cfg"
script = Path(__file__).resolve()
app.__file__ = str(script)


def restrict():
    rooms.BUCKET = os.environ["QA_BUCKET"].encode("ascii")
    allowed = os.environ["QA_PEER"]
    if not rooms.USER.fullmatch(allowed):
        raise ValueError("Missing test peer")
    start = sdk.Radio.start

    def restricted(radio, *args, **kwargs):
        uid = start(radio, *args, **kwargs)
        radio.allowed = allowed
        return uid

    sdk.Radio.start = restricted


def desktop():
    if app.running():
        raise RuntimeError("Voyage already open")
    steam, binary = app.detect()
    assert app.installed(binary)
    seed = app.PROFILES / "test1/Saved/SaveGames/CC_Checkpoint.sav"
    app.check_save(seed)
    base = Path(tempfile.mkdtemp(dir=root / ".local", prefix="desktop-"))
    world, key = secrets.token_hex(8), secrets.token_hex(32)
    print(base.name, world, flush=True)
    name = "QA " + secrets.token_hex(3)
    print(name, flush=True)
    cfg = sdk.settings(None)
    radio = sdk.Radio(app.PROFILES / "Epic")
    try:
        local = radio.start(secrets.token_hex(32), client=cfg)
    finally:
        radio.close()
    bucket = "CC-Test-" + secrets.token_hex(12)
    os.environ["QA_BUCKET"] = bucket
    os.environ["USERPROFILE"] = str(base / "test")
    app.DATA = base / "test/AppData/Local"
    app.PROFILES = app.DATA / "CaretakerCoop"
    # Separate the host's local Unreal mailbox from the future promoted guest.
    folder, h = app.prepare(binary, 1, secrets.token_hex(8), seed)
    io = h.parent
    g = io / app.profile_name(world, 2)
    promoted = io / app.profile_name(world, 1)
    log = binary / "ue4ss/UE4SS.log"
    done = threading.Event()
    errors = []

    def connect(slot, remote, token, folder, box):
        r = LinuxRadio(cfg, name if slot == 1 else "", world, name if slot == 2 else "")
        r.isolation = bucket, local
        stop = threading.Event()

        def work():
            try:
                session.run(
                    app.BRIDGE,
                    None,
                    slot,
                    remote,
                    box,
                    folder,
                    token,
                    r,
                    stop,
                    app.FLAGS,
                    migrate=True,
                )
            except Exception as e:
                errors.append(e)
                print("Worker failure", type(e).__name__, str(e), flush=True)

        t = threading.Thread(target=work, daemon=True)
        t.start()
        return r, t, stop

    def wait(fn, timeout=300):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            if errors:
                raise errors[0]
            if done.is_set() or (base / "finish").exists():
                raise InterruptedError
            try:
                if fn():
                    return
            except FileNotFoundError:
                pass
            time.sleep(0.2)
        raise TimeoutError(fn.__code__.co_firstlineno)

    r, t, stop = connect(1, None, key, folder, h)

    def feed(box, dest, until):
        counts = collections.Counter()
        pose = None
        n = 0
        while not until() and not done.is_set() and not (base / "finish").exists():
            if errors:
                raise errors[0]
            f = box / "in.msg"
            if f.exists():
                try:
                    data = f.read_text(errors="replace").splitlines()
                    f.unlink()
                except OSError:
                    continue
                for line in data:
                    m = line.split("|")
                    if len(m) < 3:
                        continue
                    counts[m[1]] += 1
                    if m[1] == "pos":
                        pose = list(map(float, m[3:7]))
            if pose and not (box / "out.msg").exists():
                n += 1
                x, y, z, yaw = pose
                a = math.radians(yaw)
                px = x + 300 * math.cos(a) - math.sin(a) * math.sin(n / 14) * 70
                py = y + 300 * math.sin(a) + math.cos(a) * math.sin(n / 14) * 70
                data = f"0|pos|{n}|{px:.1f}|{py:.1f}|{z:.1f}|{yaw+180:.1f}|\n0|anim|{n}|0|{-int(90*math.cos(n/14))}|0|-|0\n"
                f = box / "out.tmp"
                f.write_text(data)
                f.replace(box / "out.msg")
            if n % 60 == 1:
                (base / dest).write_text(str((n, counts)))
            time.sleep(0.05)
        print(dest, counts, flush=True)

    def monitor():
        nonlocal r, t, stop
        try:
            wait(lambda: (g / "game.status").exists(), 600)
            assert app.digest(seed) == app.digest(
                app.PROFILES / g.name / "Saved/SaveGames/CC_World.sav"
            )
            assert local in r.relay_peers
            print(
                "PASS real guest active on Epic relay with identical starting world",
                flush=True,
            )
            shutil.copyfile(log, base / "join.log")
            args = [
                "-UserDir=" + str(folder),
                "-ccProfile=" + folder.name,
                "-ccRole=host",
                "-windowed",
                "-ResX=800",
                "-ResY=450",
                "-WinX=0",
                "-WinY=60",
                "-Multiprocess",
                "-NoSplash",
            ]
            p = subprocess.Popen(
                [binary.parents[2] / "Voyage.exe", *args], cwd=binary.parents[2]
            )
            print("Started game launcher for second local profile", p.pid, flush=True)
            wait(lambda: (h / "game.status").exists() or p.poll() is not None, 210)
            print(
                "Second launcher result",
                p.poll(),
                "world heartbeat",
                (h / "game.status").exists(),
                flush=True,
            )
            if (h / "game.status").exists():
                wait(lambda: (base / "loss").exists(), 1200)
            else:
                print("Second world unavailable. Scripted peer starting.", flush=True)
                feed(h, "guest-events", lambda: (base / "loss").exists())
            if done.is_set() or (base / "finish").exists():
                return
            wait(lambda: (h / "standby").read_text() == "2")
            shutil.copyfile(log, base / "guest.log")
            stop.set()
            t.join(15)
            assert not t.is_alive()
            print("Stopped host transport without handoff", flush=True)
            wait(lambda: (promoted / "game.status").exists(), 420)
            plan = app.transition(g, 2, world, key, True)
            assert plan and plan[0] == "promote" and not plan[-1] and plan[2] != key
            newfolder = app.PROFILES / promoted.name
            assert app.digest(plan[3]) == app.digest(
                newfolder / "Saved/SaveGames/CC_World.sav"
            )
            print("PASS automatic promotion and restored matching world", flush=True)
            newpeer, box = app.prepare(base / "Win64", 2, world)
            r, t, stop = connect(2, local, plan[2], newpeer, box)
            wait(lambda: (box / "ready").exists() and local in r.relay_peers)
            print("PASS found and rejoined replacement host", flush=True)
            feed(box, "promoted-events", lambda: (base / "finish").exists())
            checkpoint = newfolder / "Saved/SaveGames/CC_Checkpoint.sav"
            if checkpoint.exists():
                print(
                    "Promoted checkpoint matches rejoined guest",
                    app.digest(checkpoint) == app.digest(box / "migration.sav"),
                    flush=True,
                )
            shutil.copyfile(log, base / "promoted.log")
        except InterruptedError:
            pass
        finally:
            stop.set()
            t.join(15)

    try:
        wait(lambda: (h / "epic.user").exists())
        os.environ["QA_PEER"] = r.uid
        m = threading.Thread(target=monitor, daemon=True)
        m.start()
        window = app.tk.Tk()
        ui = app.Launcher(window)
        window.mainloop()
    finally:
        done.set()
        if "m" in locals():
            m.join(20)
        stop.set()
        t.join(15)


if __name__ == "__main__":
    if sys.argv[1:] == ["--desktop"]:
        desktop()
    elif sys.argv[1:2] == ["--rooms"]:
        restrict()
        rooms.query_worker(app.PROFILES / "Epic", sys.argv[2:])
    elif sys.argv[1:2] in (["--epic-worker"], ["--epic-probe"]):
        restrict()
        session.worker(
            app.BRIDGE,
            app.PROFILES,
            app.detect()[1],
            app.FLAGS,
            sys.argv[2:],
            probe=sys.argv[1] == "--epic-probe",
        )
    else:
        raise SystemExit("Use --desktop to start the interactive Steam test")
