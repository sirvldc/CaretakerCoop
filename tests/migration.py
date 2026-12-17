"""Exercise the launcher controller, four Rust processes and real checkpoint transfer.
--steam runs a guest through a planned promotion in a fresh disposable world."""

from pathlib import Path
import os, sys, time, tempfile, secrets, subprocess, shutil, socket
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import launcher as app

live = "--steam" in sys.argv
crash = "--crash" in sys.argv
if "--bridge" in sys.argv:
    app.BRIDGE = Path(sys.argv[sys.argv.index("--bridge") + 1]).resolve()
(ROOT / ".local").mkdir(exist_ok=True)
base = Path(tempfile.mkdtemp(dir=ROOT / ".local", prefix="migration-"))
print(base, flush=True)
world = secrets.token_hex(8)
key = secrets.token_hex(32)
host = "127.0.0.1"
if live:
    if app.running():
        raise RuntimeError("Voyage already open")
    steam, binary = app.detect()
    seed = app.PROFILES / "test1/Saved/SaveGames/CC_Checkpoint.sav"
    app.check_save(seed)
    app.install(binary)
else:
    binary = base / "Win64"
    app.DATA = base
    app.PROFILES = base / "CaretakerCoop"
    app.running = lambda: False
    steam = None
    port = socket.socket()
    port.bind((host, 0))
    ephemeral = port.getsockname()[1]
    port.close()
    command = app.bridge_command

    def local_command(*args):
        data = command(*args)
        data[2] = f"{host}:{ephemeral}"
        return data

    app.bridge_command = local_command
    seed = base / "world.sav"
    seed.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(200000))


def wait(test, timeout=10):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if test():
            return
        time.sleep(0.08)
    raise RuntimeError(
        f"Timeout at line {test.__code__.co_firstlineno}. Logs in {base}"
    )


clients = []


def client(slot):
    c = app.Launcher.__new__(app.Launcher)
    for (
        name
    ) in "mode status prompt start token select quick seat file code addr root copy address".split():
        setattr(c, name, Mock())
    c.mode.get.return_value = "Join"
    c.world, c.key, c.player, c.source, c.migrate = world, key, slot, None, True
    c.steam, c.binary = steam, binary
    c.open_session(host)
    clients.append(c)
    wait(lambda: (c.channel / "ready").exists())
    assert app.digest(c.folder / "Saved/SaveGames/CC_World.sav") == app.digest(seed)
    return c


folder = base / "CaretakerCoop/test1"
channel = base / "io/test1"
app.copy_verified(seed, folder / "Saved/SaveGames/CC_World.sav")
server = app.start_bridge(1, host, channel, folder, key)
try:
    wait(lambda: (channel / "ready").exists())
    elected = client(2)
    print("Guest profile", elected.folder, flush=True)
    wait(
        lambda: (channel / "standby").is_file()
        and (channel / "standby").read_text() == "2"
    )
    if live:
        limit = time.monotonic() + 260
        prev = None
        down = False
        while time.monotonic() < limit:
            elected.watch()
            status = elected.status.set.call_args.args[0]
            if status != prev:
                print(status, flush=True)
                prev = status
            if not elected.proc:
                raise RuntimeError(status)
            if (
                not down
                and (elected.channel / "game.status").exists()
                and (elected.channel / ("inv_" + elected.folder.name + ".txt")).exists()
            ):
                time.sleep(2)
                shutil.copyfile(binary / "ue4ss/UE4SS.log", base / "guest.log")
                if crash:
                    # Only the scripted server process created by this fixture.
                    server.kill()
                    server.wait(5)
                    print("Unexpected server loss", flush=True)
                else:
                    (channel / "stop").touch()
                    print("Planned server departure", flush=True)
                down = True
            if (
                down
                and elected.player == 1
                and elected.key != key
                and (elected.channel / "game.status").exists()
                and (elected.folder / "Saved/SaveGames/CC_Checkpoint.sav").exists()
            ):
                shutil.copyfile(binary / "ue4ss/UE4SS.log", base / "host.log")
                print(
                    "PASS Steam guest promoted and created a real host checkpoint",
                    flush=True,
                )
                break
            time.sleep(1)
        else:
            raise TimeoutError("Steam handover")
    else:
        client(3)
        client(4)
        if "--retire" in sys.argv:
            (elected.channel / "stop").touch()
            elected.proc.wait(4)
            wait(lambda: (channel / "standby").read_text() == "3")
            clients[1].proc.kill()
            clients[1].proc.wait(4)
            wait(lambda: (channel / "retired").exists(), 35)
            assert server.wait(5) == 0
            print(
                "PASS graceful backup replacement and host retirement after unexpected backup loss"
            )
            sys.exit(0)
        updated = folder / "Saved/SaveGames/CC_Checkpoint.sav"
        updated.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(153000))
        wait(
            lambda: all(
                app.digest(c.channel / "migration.sav") == app.digest(updated)
                for c in clients
            )
        )
        (elected.channel / ("inv_" + elected.folder.name + ".txt")).write_text(
            "only-seat-two"
        )
        if crash:
            server.kill()
        else:
            (channel / "stop").touch()
        server.wait(4)
        print(
            "Host down. Waiting for",
            "crash timeout" if crash else "planned handoff",
            flush=True,
        )

        def promoted():
            for c in clients:
                if c.key == key:
                    c.recover()
            return all(c.key != key and (c.channel / "ready").exists() for c in clients)

        wait(promoted, 75)
        assert [c.player for c in clients] == [1, 3, 4]
        assert len(set(c.key for c in clients)) == 1
        assert (elected.channel / "handover.txt").read_text() == "only-seat-two"
        for c in clients:
            assert app.digest(c.folder / "Saved/SaveGames/CC_World.sav") == app.digest(
                updated
            )
        wait(
            lambda: (
                (elected.channel / "network.status").read_text() == "3,4"
                if (elected.channel / "network.status").exists()
                else False
            )
        )
        for c in clients:
            for f in ("in.msg", "out.msg"):
                (c.channel / f).unlink(missing_ok=True)
        (clients[1].channel / "out.tmp").write_text("0|doorpos|33|migrated\n")
        (clients[1].channel / "out.tmp").replace(clients[1].channel / "out.msg")
        delivered = set()

        def drain():
            for c in (elected, clients[2]):
                path = c.channel / "in.msg"
                if path.exists():
                    data = path.read_text().splitlines()
                    path.unlink()
                    if "3|doorpos|33|migrated" in data:
                        delivered.add(c.player)
            return delivered == {1, 4}

        wait(drain)
        print(
            "PASS migrated 4 to 3, rotated invitation, transferred checkpoint and local inventory, resumed traffic"
        )
finally:
    for c in clients:
        if c.proc and c.proc.poll() is None:
            (c.channel / "stop").touch()
            c.proc.wait(5)
    if server.poll() is None:
        (channel / "stop").touch()
        server.wait(5)
