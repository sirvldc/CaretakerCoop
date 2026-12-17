"""Local Steam smoke test. Never changes the original world or Steam settings."""

from pathlib import Path
import sys, time, secrets, tempfile, socket, subprocess, os, shutil

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import launcher as app

if app.running():
    raise RuntimeError("Close active Voyage first")
steam, win = app.detect()
assert app.installed(win)
seed = app.PROFILES / "test1/Saved/SaveGames/CC_Checkpoint.sav"
app.check_save(seed)
world = secrets.token_hex(8)
key = secrets.token_hex(32)
base = Path(tempfile.mkdtemp(dir=root / ".local", prefix="pair-"))
print(base, world, flush=True)
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    endpoint = "127.0.0.1:" + str(sock.getsockname()[1])
servers = []
profiles = {}


def wait(condition, timeout):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if condition():
            return True
        if any(c.poll() != None for c, d in servers):
            raise RuntimeError("Bridge failure")
        if (base / "stop").exists():
            return False
        time.sleep(0.25)
    return False


def launch(slot):
    folder, io = profiles[slot]
    flags = [
        "-UserDir=" + str(folder),
        "-ccProfile=" + folder.name,
        "-ccRole=" + ("host" if slot == 1 else "guest"),
        "-windowed",
        "-ResX=800",
        "-ResY=450",
        "-WinX=" + str(10 + 820 * (slot - 1)),
        "-WinY=90",
        "-Multiprocess",
        "-NoSplash",
    ]
    if slot == 1:
        return subprocess.Popen([steam, "-applaunch", "1783560", *flags])
    return subprocess.Popen([win.parents[2] / "Voyage.exe", *flags], cwd=win.parents[2])


def active(i):
    f = profiles[i][1] / "game.status"
    return f.exists() and time.time() - f.stat().st_mtime < 7


try:
    for i in [1, 2]:
        folder, io = app.prepare(win, i, world, seed if i == 1 else None)
        profiles[i] = folder, io
        with (base / f"node{i}.log").open("wb") as log:
            proc = subprocess.Popen(
                [app.BRIDGE, str(i), endpoint, io, folder],
                env={**os.environ, "CC_KEY": key, "CC_MIGRATION": "0"},
                stdout=log,
                stderr=log,
            )
        servers.append((proc, io))
        assert wait(lambda: (io / "ready").exists(), 10)
        assert app.digest(folder / "Saved/SaveGames/CC_World.sav") == app.digest(seed)
    launch(1)
    if not wait(lambda: active(1), 200):
        raise RuntimeError("Host did not enter world")
    print("Host active", flush=True)
    shutil.copyfile(win / "ue4ss/UE4SS.log", base / "host.log")
    guest = launch(2)
    print("Guest launcher", guest.pid, flush=True)
    if not wait(lambda: active(2), 85):
        print(
            "Second launcher result", guest.poll(), "host active", active(1), flush=True
        )
        if not wait(lambda: active(2), 90):
            raise RuntimeError("No second guest heartbeat")
    print("Guest active", flush=True)
    t0 = time.monotonic()
    with (base / "rosters.txt").open("w") as log:
        while time.monotonic() - t0 < 900 and not (base / "stop").exists():
            for i, (folder, io) in profiles.items():
                if active(i):
                    print(
                        int(time.monotonic() - t0),
                        i,
                        (io / "game.status").read_text(),
                        file=log,
                        flush=True,
                    )
                    app.persist(folder, io)
            if not any(active(i) for i in profiles):
                break
            time.sleep(2)
finally:
    for proc, d in servers:
        (d / "stop").touch()
        proc.wait(timeout=5)
