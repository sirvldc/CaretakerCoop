"""Windows packaged worker migrating from a live Linux EOS host, optionally with Steam."""

import sys, time, threading, secrets, tempfile, shutil, os
from types import SimpleNamespace
from unittest.mock import Mock, patch
from pathlib import Path
from epic_live import LinuxRadio, root
import launcher as app
import epic_session as session
import epic_sdk as sdk

public = "--public-test" in sys.argv
if public:
    sys.argv.remove("--public-test")
release = "--release" in sys.argv
if release:
    sys.argv.remove("--release")
if sys.argv[1:] not in (["--live"], ["--steam"], ["--crash"], ["--steam-crash"]):
    raise SystemExit(
        "Use --live for packaged workers, --crash for unplanned loss or --steam to launch Voyage."
    )
live = sys.argv[1] in ("--steam", "--steam-crash")
crash = sys.argv[1] in ("--crash", "--steam-crash")
if public and (live or not release or app.running()):
    raise SystemExit(
        "Public test requires --release with a headless test and Voyage closed"
    )
if live and app.running():
    raise RuntimeError("Voyage already open")
steam, binary = app.detect()
assert app.installed(binary)
exe = (
    root
    / "dist"
    / ("CaretakerCoop-Windows-x64.exe" if release else "CaretakerCoop-Epic-Preview.exe")
)
assert exe.is_file()
world, key = secrets.token_hex(8), secrets.token_hex(32)
base = Path(tempfile.mkdtemp(dir=root / ".local", prefix="eos-"))
print(base, world, flush=True)
seed = app.PROFILES / "test1/Saved/SaveGames/CC_Checkpoint.sav"
title = ""
client = None
if public:
    seed = base / "test.sav"
    seed.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(262144))
    os.environ["USERPROFILE"] = str(base / "fixture")
    app.DATA = base / "fixture/AppData/Local"
    app.PROFILES = app.DATA / "CaretakerCoop"
    title = "Migration " + secrets.token_hex(4)
    client = sdk.settings(root / ".local/dist-client/client.dat")
app.check_save(seed)
errors = []
stop = threading.Event()
threads = []
c = app.Launcher.__new__(app.Launcher)
c.public, c.session_title = public, title
for widget in ("name_input", "join_panel", "host_panel", "warning"):
    setattr(c, widget, Mock())
for (
    name
) in "mode status prompt start token select quick seat file code addr root copy address".split():
    setattr(c, name, Mock())
c.mode.get.return_value = "Join"
c.world, c.key, c.player, c.source, c.migrate, c.online = (
    world,
    key,
    2,
    None,
    True,
    True,
)
c.steam, c.binary, c.proc = steam, binary, None


def wait(check, limit=120, watch=False):
    last = ""
    end = time.monotonic() + limit
    while time.monotonic() < end:
        if errors:
            raise errors[0]
        if watch:
            if live:
                c.watch()
                current = c.status.set.call_args.args[0]
                if current != last:
                    print(current, flush=True)
                    last = current
            else:
                # This headless fixture has no game. A separate Voyage instance
                # must never receive restart requests from a transport test.
                assert not c.launched
                (c.channel / "epic.alive").touch()
                with patch.object(app, "running", return_value=False):
                    c.recover()
            if c.proc is None or (
                c.proc.poll() is not None
                and not c.moving
                and not (c.channel / "transition").exists()
            ):
                raise RuntimeError("Packaged worker stopped. Check local profile log")
        if check():
            return
        time.sleep(0.65 if watch else 0.1)
    raise TimeoutError(check.__code__.co_firstlineno)


def linux(slot, token, remote):
    radio = LinuxRadio(
        client, title if slot == 1 else "", world, title if slot == 2 else ""
    )
    name = app.profile_name(world, slot)
    folder = base / "CaretakerCoop" / name
    channel = base / "io" / name
    channel.mkdir(parents=True)
    (folder / "Saved/SaveGames").mkdir(parents=True)
    if slot == 1:
        app.copy_verified(seed, folder / "Saved/SaveGames/CC_World.sav")

    def work():
        try:
            session.run(
                app.BRIDGE,
                None,
                slot,
                remote,
                channel,
                folder,
                token,
                radio,
                stop,
                app.FLAGS,
                migrate=True,
            )
        except Exception as e:
            errors.append(e)

    t = threading.Thread(target=work, daemon=True)
    t.start()
    threads.append(t)
    return radio, channel


def check_checkpoint():
    p = c.folder / "Saved/SaveGames/CC_Checkpoint.sav"
    return (
        (c.channel / "game.status").exists() and p.is_file() and p.stat().st_size > 64
    )


def finishing():
    (c.channel / "epic.alive").touch()
    return not app.running() or (base / "stop").exists()


try:
    with patch.object(
        session, "sys", SimpleNamespace(frozen=True, executable=str(exe))
    ):
        host, channel = linux(1, key, None)
        wait(lambda: (channel / "ready").exists())
        if crash and not live:
            probe_folder, probe_channel = app.prepare(binary, 3, world)
            probe = session.launch(
                3,
                host.uid,
                probe_channel,
                probe_folder,
                key,
                app.__file__,
                app.FLAGS,
                probe=True,
            )
            (probe_channel / "epic.alive").touch()
            assert probe.wait(100) == 0 and not (probe_channel / "ready").exists()
            print(
                "PASS authenticated Epic follower probe without joining the world",
                flush=True,
            )
        c.open_session(host.uid)
        wait(
            lambda: (channel / "standby").is_file()
            and (channel / "standby").read_text() == "2"
            and (c.channel / "ready").exists(),
            120,
            True,
        )
        assert app.digest(c.folder / "Saved/SaveGames/CC_World.sav") == app.digest(seed)
        assert (c.channel / "epic.user").read_text() in host.relay_peers
        print(
            "PASS packaged Windows guest ready and selected as relay backup", flush=True
        )
        if live:
            wait(
                lambda: (c.channel / "game.status").exists()
                and (c.channel / ("inv_" + c.folder.name + ".txt")).exists(),
                600,
                True,
            )
            shutil.copyfile(binary / "ue4ss/UE4SS.log", base / "guest.log")
        time.sleep(2)
        if crash:
            stop.set()
            threads[0].join(15)
            stop.clear()
        else:
            (channel / "stop").touch()
        print("Previous host offline", flush=True)
        old_channel = c.channel
        wait(
            lambda: c.player == 1
            and (c.channel / "ready").exists()
            and (c.channel / "epic.user").exists(),
            170,
            True,
        )
        assert (old_channel / "transition").read_text().split()[-1] == (
            "0" if crash else "1"
        )
        assert c.key != key and app.digest(
            c.folder / "Saved/SaveGames/CC_World.sav"
        ) == app.digest(seed)
        print(
            "PASS automatic promotion with rotated invitation and matching save",
            flush=True,
        )
        if live:
            wait(check_checkpoint, 240, True)
            print("PASS promoted game created checkpoint", flush=True)
        other, guest = linux(2, c.key, (c.channel / "epic.user").read_text())
        wait(lambda: (guest / "ready").exists(), 120, True)
        assert (c.channel / "epic.user").read_text() in other.relay_peers
        if public:
            print(
                "PASS Ubuntu found the same game name under the new owner", flush=True
            )
        print("PASS previous host rejoined the promoted game through Epic", flush=True)
        if live:
            wait(
                lambda: check_checkpoint()
                and app.digest(guest / "migration.sav")
                == app.digest(c.folder / "Saved/SaveGames/CC_Checkpoint.sav"),
                100,
                True,
            )
            print("PASS host checkpoint matches guest over EOS", flush=True)
            wait(finishing, 270, False)
            shutil.copyfile(binary / "ue4ss/UE4SS.log", base / "promoted.log")
        else:
            (guest / "out.msg").write_text("0|doorpos|33|migrated\n")

            def delivered():
                path = c.channel / "in.msg"
                if not path.exists():
                    return False
                lines = path.read_text().splitlines()
                path.unlink()
                return "2|doorpos|33|migrated" in lines

            wait(delivered, 35, True)
            print("PASS resumed guest traffic to packaged host", flush=True)
finally:
    stop.set()
    if c.proc and c.proc.poll() is None:
        (c.channel / "stop").touch()
        c.proc.wait(15)
    for t in threads:
        t.join(12)
if errors:
    raise errors[0]
