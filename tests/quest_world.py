"""Opt-in real Steam quest test on a disposable co-op profile, LAN loopback only."""

from pathlib import Path
import sys, tempfile, time, socket, secrets, shutil

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import launcher as app


def test(previous=None):
    steam, win = app.detect()
    if app.running() or not app.installed(win):
        raise RuntimeError("Requires Voyage closed and installed mod")
    seed = app.PROFILES / "test1/Saved/SaveGames/CC_Checkpoint.sav"
    if previous:
        import re

        if not re.fullmatch("quest-[a-zA-Z0-9_-]+", previous):
            raise ValueError("Use the name of a previous quest test directory")
        (seed,) = (root / ".local" / previous / "Win64").rglob("migration.sav")
    app.check_save(seed)
    base = Path(tempfile.mkdtemp(dir=root / ".local", prefix="quest-"))
    print(base.name, flush=True)
    app.DATA = base / "test/AppData/Local"
    app.PROFILES = app.DATA / "CaretakerCoop"
    script = win / "ue4ss/Mods/CaretakerCoop/Scripts/quests.lua"
    new = root / "mod/Scripts/quests.lua"
    if script.resolve() != script or app.digest(script) not in {
        "1a8987567f272d4d4171ffcc01bd3bd9b7681ece225ed2fbb5b7fa4c6af7e109",
        app.digest(new),
    }:
        raise RuntimeError("Expected a recognized quest script")
    backup = base / "original.lua"
    app.copy_verified(script, backup)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 47836))
    procs = []
    world, key = secrets.token_hex(8), secrets.token_hex(32)

    def wait(cond, timeout=240):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            if cond():
                return
            if any(p.poll() != None for p, ch in procs):
                raise RuntimeError("Bridge failure")
            time.sleep(0.1)
        raise TimeoutError

    try:
        for i in [1, 2]:
            folder, box = app.prepare(
                win if i == 1 else base / "Win64", i, world, seed if i == 1 else None
            )
            if i == 1:
                host, channel = folder, box
            p = app.start_bridge(i, "127.0.0.1", box, folder, key, False)
            procs.append((p, box))
            wait(lambda: (box / "ready").exists(), 15)
        app.safe_copy(new, script)
        print("Prepared copied world", world, flush=True)
        app.launch(steam, host, 1)
        wait(app.running, 90)
        sent = set()
        records = []
        while app.running():
            path = box / "in.msg"
            if path.exists():
                try:
                    lines = path.read_text(errors="replace").splitlines()
                    path.unlink()
                except OSError:
                    continue
                for m in lines:
                    if m.startswith(("1|recycle|", "1|questtask|", "1|questdone|")):
                        print("peer received", m, flush=True)
                        records.append(m)
                        (base / "records.txt").write_text("\n".join(records))
            for marker, msg in [
                ("partial", "recycle|55|1|4\n0|recycle|56|1|2"),
                ("complete", "questtask|57|DA_Quest_Main_NEW_Rags_to_Riches|1"),
            ]:
                if (
                    marker not in sent
                    and (base / marker).exists()
                    and not (box / "out.msg").exists()
                ):
                    tmp = box / "out.part"
                    tmp.write_text("0|" + msg + "\n")
                    tmp.replace(box / "out.msg")
                    sent.add(marker)
                    print("sent", marker, flush=True)
            time.sleep(0.05)
        shutil.copyfile(win / "ue4ss/UE4SS.log", base / "result.log")
    finally:
        if app.digest(script) == app.digest(new):
            app.safe_copy(backup, script)
            assert app.digest(script) == app.digest(backup)
            print("Restored original quest script", flush=True)
        for p, ch in procs:
            (ch / "stop").touch()
            p.wait(8)


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3) or sys.argv[1] != "--steam":
        raise SystemExit(
            "Pass --steam, optionally followed by a previous quest test folder name"
        )
    test(sys.argv[2] if len(sys.argv) == 3 else None)
