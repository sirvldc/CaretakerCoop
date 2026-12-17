"""Public game tests. --live uses the packaged EXE and temporary, generated data only."""

import os, secrets, sys, tempfile, time, threading
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import epic_rooms as rooms
import epic_sdk as sdk
import epic_session as session
from epic_live import LinuxRadio


def local(base):
    for title in ("A", "West Pier - 15", "x" * 20):
        room = rooms.identifier(title)
        assert rooms.label(room) == title and rooms.entry_key(room) != rooms.entry_key(
            rooms.identifier(title)
        )
        assert not rooms.label(room + "0a")
    for title in ("", "x" * 21, "@all", "A\nB", "..", "A/"):
        try:
            rooms.identifier(title)
        except ValueError:
            continue
        raise AssertionError("Unsafe title accepted")
    seats = rooms.Seats("a" * 16, "b" * 64, base)
    request = b"JOIN4" + bytes(16)
    assert seats.answer("A", request[:-1]) is None
    with patch("time.monotonic", return_value=10):
        for who, slot in zip("AABCD", b"22340"):
            assert seats.answer(who, request)[21] == slot
    (base / "network.status").write_text("1,2,4")
    with patch("time.monotonic", return_value=56):
        assert seats.answer("D", request)[21:22] == b"3"
        assert seats.answer("E", request)[21:] == b"0"
    print(
        "PASS room IDs, validation, seat retries, capacity, expiry and occupied seats"
    )


def live(base):
    import launcher as app

    assert not app.running()
    binary = app.detect()[1]
    exe = root / "dist/CaretakerCoop-Windows-x64.exe"
    assert exe.is_file() and not sdk.bundled().exists()
    frozen = SimpleNamespace(frozen=True, executable=str(exe))
    cfg = sdk.settings(root / ".local/dist-client/client.dat")
    world, key = secrets.token_hex(8), secrets.token_hex(32)
    title = "Test " + secrets.token_hex(4)
    seed = base / "test.sav"
    seed.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(262144))
    app.DATA = base / "AppData/Local"
    app.PROFILES = app.DATA / "CaretakerCoop"
    linux = LinuxRadio(cfg, title, world)
    errors = []
    stop = threading.Event()
    host, h = app.prepare(base / "Win64", 1, world, seed)
    guest, g = app.prepare(binary, 2, world)
    proc = None

    def host_loop():
        try:
            session.run(
                app.BRIDGE,
                None,
                1,
                None,
                h,
                host,
                key,
                linux,
                stop,
                app.FLAGS,
                migrate=True,
            )
        except Exception as exc:
            errors.append(exc)

    def wait(fn, channel=None):
        end = time.monotonic() + 130
        while time.monotonic() < end:
            if errors:
                raise errors[0]
            if channel:
                (channel / "epic.alive").touch()
                if proc.poll() is not None:
                    error = channel / "epic.error"
                    raise RuntimeError(
                        error.read_text()
                        if error.exists()
                        else "Packaged worker stopped"
                    )
            try:
                if fn():
                    return
            except FileNotFoundError:
                pass
            time.sleep(0.05)
        raise TimeoutError("Room test timed out")

    def query(*args):
        return rooms.query(app.PROFILES, None, app.FLAGS, *args)

    def deliver(src, dst, sent, received):
        p = src / "out.tmp"
        p.write_text(sent + "\n")
        p.replace(src / "out.msg")

        def seen():
            f = dst / "in.msg"
            msgs = f.read_text().splitlines()
            f.unlink()
            return received in msgs

        wait(seen, g)

    t = threading.Thread(target=host_loop, daemon=True)
    with patch.dict(os.environ, USERPROFILE=str(base)), patch.object(
        session, "sys", frozen
    ), patch.object(rooms, "sys", frozen):
        t.start()
        try:
            wait(lambda: (h / "epic.user").exists())
            for _ in range(5):
                found = [r for r in query() if r[:2] == [title, linux.uid]]
                if found:
                    break
                time.sleep(3)
            assert found and (app.PROFILES / "Epic" / sdk.DLL).exists()
            assert not (app.PROFILES / "Epic/client.dat").exists()
            print(
                "PASS fresh EXE runtime download, login and room search without client.dat"
            )
            dest = found[0][1:]
            slot, invite = query(dest)
            assert slot == 2 and rooms.epic_pipe.parse(invite) == (
                linux.uid,
                world,
                key,
            )
            print("PASS automatic relay reservation")
            (g / "epic.alive").touch()
            proc = session.launch(
                slot, linux.uid, g, guest, key, None, app.FLAGS, migrate=True
            )
            wait(lambda: (g / "ready").exists(), g)
            wait(lambda: (g / "epic.user").read_text() in linux.relay_peers, g)
            assert (
                guest / "Saved/SaveGames/CC_World.sav"
            ).read_bytes() == seed.read_bytes()
            deliver(g, h, "1|pinvd|10|copper", "2|pinvd|10|copper")
            deliver(h, g, "0|pos|7|1|2|3|4", "1|pos|7|1|2|3|4")
            print(
                "PASS public join, relayed connection, identical world and two-way messages"
            )
            (g / "stop").touch()
            assert proc.wait(20) == 0
            (h / "stop").touch()
            t.join(20)
            assert not errors and not t.is_alive()
            for _ in range(4):
                if found[0] not in query():
                    break
                time.sleep(3)
            else:
                raise AssertionError("Stale public game")
            print("PASS listing removed on exit")
            new = secrets.token_hex(8)
            folder, g = app.prepare(binary, 1, new, seed)
            (g / "epic.alive").touch()
            proc = session.launch(
                1,
                None,
                g,
                folder,
                secrets.token_hex(32),
                None,
                app.FLAGS,
                migrate=True,
                title=title,
            )
            wait(lambda: (g / "ready").exists() and (g / "epic.user").exists(), g)
            print("PASS packaged Windows host published a game")
            (g / "stop").touch()
            assert proc.wait(20) == 0
        finally:
            stop.set()
            (g / "stop").touch()
            if proc:
                proc.wait(30)
            t.join(20)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        local(Path(tmp))
    if sys.argv[1:] == ["--live"]:
        with tempfile.TemporaryDirectory(dir=root / ".local") as tmp:
            live(Path(tmp))
