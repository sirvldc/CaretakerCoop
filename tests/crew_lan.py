"""Exercise four independent Lua VMs and release bridges, then promote seat 3."""

import os, secrets, socket, subprocess, sys, tempfile, time
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / ".local/python")]
from lupa.lua54 import LuaRuntime
import launcher as app

binary = Path(sys.argv[1] if len(sys.argv) > 1 else app.BRIDGE).resolve()
world = secrets.token_hex(8)
fixture = (ROOT / "tests/gameplay.lua").read_text(encoding="utf-8-sig")
processes = {}
players = {}


def stop():
    for proc, io in processes.values():
        (io / "stop").touch()
    for proc, io in processes.values():
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.terminate()
            proc.wait()
            raise
    processes.clear()
    players.clear()


def checkpoint_matches(path, expected):
    # A Windows reader can briefly lose access during an atomic replacement.
    # Keep polling within wait's existing timeout, then require an exact match.
    try:
        return path.read_bytes() == expected
    except (PermissionError, FileNotFoundError):
        return False


def wait(check):
    end = time.monotonic() + 12
    while time.monotonic() < end:
        assert all(p.poll() is None for p, d in processes.values())
        for vm in players.values():
            vm.pull()
        if check():
            return
        time.sleep(0.015)
    raise AssertionError(
        (check.__code__.co_firstlineno, [v.snapshot() for v in players.values()])
    )


def launch(source):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        addr = "127.0.0.1:" + str(s.getsockname()[1])
    key = secrets.token_hex(32)
    for i in range(1, 5):
        folder, io = app.prepare(root, i, world, source if i == 1 else None)
        proc = subprocess.Popen(
            [binary, str(i), addr, io, folder],
            env={**os.environ, "CC_KEY": key},
            stdout=subprocess.DEVNULL,
        )
        processes[i] = (proc, io)
        wait(lambda: (io / "ready").exists())
        assert (
            folder / "Saved/SaveGames/CC_World.sav"
        ).read_bytes() == source.read_bytes()
        vm = LuaRuntime()
        vm.globals().seat = i
        vm.globals().profile = folder.name
        vm.globals().scripts = (ROOT / "mod/Scripts").as_posix()
        vm.execute("package.path=scripts..'/?.lua'; package.loaded.UEHelpers={}")
        vm.execute(fixture)
        players[i] = vm.globals()
    for i, v in players.items():
        v.emit("pos", i * 10, 1, 2, 10, "boat1")
    wait(lambda: all(v.snapshot()[0] == 3 for v in players.values()))


def run():
    src = root / "seed.sav"
    src.write_bytes(bytes.fromhex("c1832a9e") + secrets.token_bytes(2000))
    launch(src)
    for v in players.values():
        v.edit(0)
    wait(lambda: all(v.received >= 3 for i, v in players.items() if i != 1))
    players[2].edit(-3)
    players[4].edit(1)
    wait(lambda: all(v.snapshot()[1] == 8 for v in players.values()))
    players[3].emit("fabq", "22", "/Game/I.I", 2)
    players[4].emit("mstate", "i22", 2)
    players[2].emit("bclaim", "boat1")
    wait(
        lambda: all(
            (i == 3 or v.snapshot()[2] == 2)
            and (i == 4 or v.snapshot()[3] == 2)
            and (i == 2 or v.snapshot()[4] == 2)
            for i, v in players.items()
        )
    )
    assert all(v.snapshot()[1] == 8 for v in players.values())
    # Stream a moving hull with a turn. A third player should not be
    # able to interrupt the driver while the helm is occupied.
    for sample in range(101):
        players[2].emit(
            "boat",
            "boat1",
            5000 + 100 * sample,
            9000,
            sample % 3,
            0,
            sample * 0.9,
            0,
            1000,
            0,
            0,
            9,
            0,
            1,
            1 + sample * 0.1,
            0.8,
            0.25,
            0,
            "",
        )
        wait(
            lambda: all(
                v.hull() and v.hull()[0] == 5000 + 100 * sample
                for i, v in players.items()
                if i != 2
            )
        )
        if sample == 50:
            players[4].emit(
                "boat", "boat1", 0, 2000, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 6, 0, 0, 0, ""
            )
    for i, v in players.items():
        if i != 2:
            assert v.hull() == (15000, 9000, 90, 1000, 0.8, 0.25, True, False)
            assert v.snapshot()[4] == 2
    print(
        "PASS 100 m simulated sailing, 90 degree turn, busy helm and bounded hull history"
    )
    players[3].emit("fabx", "22", "all", 0)
    wait(lambda: all(v.snapshot()[2] == 0 for v in players.values()))
    # Both guests have already moved the same last stack into their packs
    # before the host sees either edit. Existing five items must survive.
    for v in players.values():
        v.withdrawing()
    players[2].take(8)
    players[4].take(8)
    wait(
        lambda: sum(v.shortages for v in players.values()) == 1
        and all(v.snapshot()[1] == 0 for v in players.values())
    )
    assert sorted(v.carried for v in players.values()) == [5, 5, 5, 13]
    print("PASS simultaneous final-stack withdrawal conserved all 28 items")
    players[1].edit(7)
    wait(lambda: all(v.snapshot()[1] == 7 for v in players.values()))
    # The receipt must work even when the targeted correction arrives later.
    for v in players.values():
        v.delayCorrection = True
    players[2].take(5)
    players[3].take(5)
    # Let the game clock advance while neither client consumes its receipt.
    players[2].stallReceipt()
    players[3].stallReceipt()
    wait(
        lambda: sum(v.shortages for v in players.values()) == 2
        and all(v.snapshot()[1] == 0 for v in players.values())
    )
    assert sum(v.carried for v in players.values()) == 35
    for v in players.values():
        v.deliverCorrection()
        v.delayCorrection = False
    assert sum(v.carried for v in players.values()) == 35, "late correction debited twice"
    print("PASS partial withdrawals granted only seven more items")
    previous = [v.carried for v in players.values()]
    players[1].edit(7)
    wait(lambda: all(v.snapshot()[1] == 7 for v in players.values()))
    players[1].take(7)
    # No guest has consumed any inbound receipt yet.
    for i in (2, 3, 4):
        players[i].take(3)
        players[i].take(4)
    wait(
        lambda: sum(v.shortages for v in players.values()) == 8
        and all(v.snapshot()[1] == 0 for v in players.values())
    )
    assert [v.carried for v in players.values()] == [previous[0] + 7, *previous[1:]], (
        previous,
        [v.carried for v in players.values()],
    )
    print("PASS host vs three guests making two withdrawals before the first receipt")
    # All guests receive every host snapshot. Do not repurpose the same
    # fixture inventory for construction while a crate reply is in flight.
    wait(lambda: all(v.receiptCount() == 12 for i, v in players.items() if i != 1))
    # Both nearest helpers lack the part. Only the fourth seat can supply it.
    for i, n in ((2, 0), (3, 0), (4, 7), (1, 10)):
        players[i].construct(n)
    for expected in (1, 2):
        wait(lambda: players[1].replies == expected)
        players[1].construct(None)
    wait(lambda: players[1].replies == 3)
    assert [v.snapshot()[1] for v in players.values()] == [13, 0, 0, 4]
    check = (
        root
        / "CaretakerCoop"
        / app.profile_name(world, 1)
        / "Saved/SaveGames/CC_Checkpoint.sav"
    )
    data = bytes.fromhex("c1832a9e") + secrets.token_bytes(205000)
    check.write_bytes(data)
    wait(
        lambda: all(
            checkpoint_matches(processes[i][1] / "migration.sav", data)
            for i in range(2, 5)
        )
    )
    origin = processes[3][1]
    (origin / ("inv_" + origin.name + ".txt")).write_text("seat3")
    time.sleep(0.35)
    app.persist(root / "CaretakerCoop" / origin.name, origin)
    stop()
    source = app.latest("crew_*_3/Crew/migration.sav")
    assert source.read_bytes() == data
    launch(source)
    assert (processes[1][1] / "handover.txt").read_text() == "seat3"
    print(
        "PASS four Lua VMs, 12 directions, concurrent container edits, fourth-seat construction, fabricator, power, boat claim and checkpoint promotion"
    )


(ROOT / ".local").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=ROOT / ".local") as temp:
    root = Path(temp).resolve()
    old = os.getcwd()
    os.chdir(root)
    try:
        with patch.multiple(app, PROFILES=root / "CaretakerCoop", DATA=root):
            run()
    finally:
        os.chdir(old)
        stop()
