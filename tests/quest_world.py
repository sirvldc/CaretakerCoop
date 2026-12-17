"""Opt-in real Steam quest test on a disposable co-op profile, LAN loopback only."""

from pathlib import Path
import sys, tempfile, time, socket, secrets, shutil

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import launcher as app


class Peer:
    """Probe only the copied world. Replay an anchored pose without moving it."""

    def __init__(self, base):
        self.base = base
        self.seq = 100
        self.start = self.last = self.helm = None
        self.pose = self.boat = self.item = None
        self.steps = set()
        self.token = None
        self.mesh = None

    def observe(self, m):
        _, kind, _, *fields = m.split("|")
        if kind in ("prop", "rest", "weld", "gone") and fields[0] == "g1999001":
            with (self.base / "flight.txt").open("a") as f:
                print(m, file=f)
        if kind == "pos" and len(fields) >= 7:
            with (self.base / "movement.txt").open("a") as out:
                print("|".join(fields[:7]), file=out)
        if kind == "gear":
            (self.base / "gear.txt").write_text(m)
        if kind == "ping":
            self.token = fields[0]
        if kind == "pos" and not self.pose:
            self.pose = fields
            self.start = time.monotonic()
        if kind == "boat" and fields[11] == "1" and fields[12] == "0":
            self.boat = fields
            if self.helm and time.monotonic() - self.helm > 3:
                self.steps.add("resumed")
        if kind == "pinv":
            (self.base / "inventory.txt").write_text(m)
            items = dict(x.rsplit("=", 1) for x in fields[0].split(";") if x)
            if not self.item:
                for path, n in items.items():
                    if 2 <= int(n) <= 500:
                        self.item, self.n = path, int(n)
                        break
            if self.item and len(fields) > 2:
                qty = int(items.get(self.item, 0))
                if fields[2] == "101" and qty == self.n - 1:
                    self.steps.add("withdrawn")
                if fields[2] == "102" and qty == self.n:
                    self.steps.add("restored")

    def send(self, box):
        t = time.monotonic()
        if (
            not self.start
            or (self.last and t - self.last < 0.04 and self.token is None)
            or (box / "out.msg").exists()
        ):
            return
        self.last = t
        elapsed = t - self.start
        messages = []

        def emit(dst, kind, *args):
            self.seq += 1
            messages.append("|".join(map(str, [dst, kind, self.seq, *args])))

        x, y, z, yaw, deck = self.pose[:5]
        import math

        angle = math.radians(float(yaw))
        # Move behind scenery for a portion of the run to exercise the HUD.
        distance = 2200 if 45 <= elapsed % 70 < 57 else 270
        emit(
            0,
            "pos",
            float(x) + distance * math.cos(angle) - 49 * math.sin(angle),
            float(y) + distance * math.sin(angle) + 49 * math.cos(angle),
            z,
            float(yaw) + 180,
            deck,
            round(elapsed, 3),
            "L" if 6 < elapsed < 9 else "W" if 9 <= elapsed < 12 else "",
        )
        if deck and elapsed > 23 and "crate" not in self.steps:
            emit(
                0,
                "drop",
                "g1999001",
                "/Game/Data/Assets/Loot/New/Metal/DA_ItemLoot_CrateSmall.DA_ItemLoot_CrateSmall",
                0,
                0,
                0,
                0,
                0,
                0,
                1,
                "w",
                deck,
                x,
                float(y) + 155,
                float(z) + 30,
            )
            self.steps.add("crate")
        if deck and elapsed > 26 and "throw" not in self.steps:
            emit(
                0,
                "prop",
                "g1999001",
                x,
                float(y) + 155,
                float(z) + 35,
                0,
                0,
                0,
                deck,
                elapsed,
            )
            emit(0, "letgo", "g1999001", 0, -550, 55)
            self.steps.add("throw")
        if deck and elapsed > 39 and "scrap" not in self.steps:
            emit(0, "gone", "g1999001")
            self.steps.add("scrap")
        # Exercise real, loaded Voyage items in the disposable profile.
        for start, key, asset in (
            (43, "ug902", "DA_Prop_PlasticPallet"),
            (54, "ug903", "DA_ItemLoot_Trash_BunkBed_01"),
        ):
            if not deck or elapsed < start:
                continue
            if key not in self.steps:
                path = f"/Game/Data/Assets/Loot/New/TrashTrash/{asset}.{asset}"
                emit(
                    0,
                    "drop",
                    key,
                    path,
                    0,
                    0,
                    0,
                    0,
                    0,
                    0,
                    1,
                    "w",
                    deck,
                    x,
                    float(y) + 175,
                    float(z) + 90,
                )
                self.steps.add(key)
            elif elapsed > start + 3 and key + "-release" not in self.steps:
                emit(
                    0,
                    "prop",
                    key,
                    x,
                    float(y) + 175,
                    float(z) + 100,
                    0,
                    0,
                    0,
                    deck,
                    elapsed,
                )
                emit(0, "letgo", key, 0, -410, 50)
                self.steps.add(key + "-release")
            elif elapsed > start + 9 and key + "-gone" not in self.steps:
                emit(0, "gone", key)
                self.steps.add(key + "-gone")
        if int(elapsed * 5) != getattr(self, "pose_tick", None):
            self.pose_tick = int(elapsed * 5)
            effect = "NS_Dismantle_Grind_Sparks" if int(elapsed) % 10 < 5 else "-"
            emit(
                0,
                "anim",
                0,
                0,
                0,
                "L" if 6 < elapsed < 9 else "W" if 9 <= elapsed < 12 else "-",
                0.75 if 6 < elapsed < 9 else 0,
                "0,0,0.5,-25,1;w,53,-20,35,0,0,0,1;w,59,15,32,0,0,0,1;-;-;w,70,0,40;"
                + effect
                + ";w,62,12,35"
                + (";w,35,0,-80,0,0,0,1;-75" if 6 < elapsed < 9 else ";-;-"),
            )
        if self.token:
            emit(1, "pong", self.token, "Deckhand")
            self.token = None
        mesh = (
            "K,/Game/AssetSets/Weapons/Repair_Tool/SK_Repair_Tool.SK_Repair_Tool"
            if int(elapsed / 10) % 2 == 0
            else "S,/Game/AssetSets/Sockets/SM_Socket_Electrical_Output.SM_Socket_Electrical_Output"
        )
        if mesh != self.mesh:
            emit(
                0,
                "gear",
                mesh
                + (
                    ",hand_rSocketTool,0,0,0,0,0,0,0.6,0.6,0.6,-"
                    if mesh.startswith("K,")
                    else ",hand_r,0,0,0,0,0,0,1,1,1,-"
                ),
            )
            self.mesh = mesh

        if elapsed > 3 and "partial" not in self.steps:
            emit(0, "recycle", 1, 4)
            emit(0, "recycle", 1, 2)
            self.steps.add("partial")
        if elapsed > 12 and "complete" not in self.steps:
            for _ in range(2):
                emit(0, "questtask", "DA_Quest_Main_NEW_Rags_to_Riches", 1)
            self.steps.add("complete")
        if elapsed > 6 and self.item and "debit" not in self.steps:
            emit(1, "givemat", "absent", self.item + "=3", 99)
            emit(1, "pinvd", self.item + "=-1", "", 101)
            self.steps.add("debit")
        if "withdrawn" in self.steps and "credit" not in self.steps:
            emit(1, "pinvd", self.item + "=1", "", 102)
            self.steps.add("credit")
        if elapsed > 15 and self.boat:
            if not self.helm:
                self.helm = t
            if t - self.helm < 1.5:
                pose = self.boat.copy()
                pose[12] = "1"
                pose[13] = str(round(float(self.boat[13]) + t - self.helm, 3))
                emit(0, "boat", *pose)
                self.steps.add("helm")
        tmp = box / "out.part"
        tmp.write_text("\n".join(messages) + "\n")
        tmp.replace(box / "out.msg")
        if getattr(self, "previous", None) != self.steps:
            (self.base / "steps.txt").write_text(" ".join(sorted(self.steps)))
            self.previous = self.steps.copy()


def verify_sync(base):
    steps = set((base / "steps.txt").read_text().split())
    expected = {"withdrawn", "restored", "partial", "complete", "helm", "resumed"}
    assert expected <= steps, expected - steps
    lines = (base / "records.txt").read_text().splitlines()
    plastic = [
        m.split("|")[-1]
        for m in lines
        if m.startswith("1|recycle|") and m.split("|")[3] == "1"
    ]
    assert plastic[0] == "0" and "4" in plastic and plastic[-1] == "10", plastic
    assert all(
        m.endswith("|0")
        for m in lines
        if m.startswith("1|recycle|") and m.split("|")[3] == "2"
    )
    done = {m.split("|")[3] for m in lines if m.startswith("1|questdone|")}
    assert len(done) == 3 and not any("Vessel_of_Tomorrow" in name for name in done)
    assert sum(m.endswith("|DA_Quest_Main_NEW_Rags_to_Riches|1") for m in lines) >= 2
    log = (base / "result.log").read_text(errors="replace")
    if "crate" in steps:
        for key in ("ug902", "ug903"):
            assert key + "-gone" in steps and f"throw {key} from seat 2" in log, key
            assert f"svetsad id {key} " in log and f"(id {key}): persistent" in log, key
    movement = [x.split("|") for x in (base / "movement.txt").read_text().splitlines()]
    paused = [i for i, x in enumerate(movement) if "P" in x[6]]
    if paused:
        assert len(paused) > 8 and paused[-1] + 1 < len(movement)
        assert all(movement[i][:5] == movement[i - 1][:5] for i in paused)
        print("PASS menu held pose for", len(paused), "updates and resumed")
    for event in (
        "crew nameplate P2 projected",
        "remote hand targets applied",
        "seat 2 ladder true",
        "seat 2 ladder false",
        "visual effect NS_Dismantle_Grind_Sparks",
        "visual effect stopped",
        "recovery: recorded grounded",
    ):
        assert event in log, event
    for error in (
        "gesture override:",
        "gesture sample:",
        "gesture effect:",
        "marker projection:",
    ):
        assert error not in log, error
    assert log.count("Rags_to_Riches task 1 requested: true") == 1
    assert "questtask=2" in log and "givemat=1" in log and "pinvd=2" in log
    assert "owner timeout, releasing helm" in log and "checkpoint request true" in log
    assert not any("[CaretakerCoop] error " in m for m in log.splitlines())
    if "crate" in steps:
        assert {"throw", "scrap"} <= steps
        trajectory = [
            m.split("|") for m in (base / "flight.txt").read_text().splitlines()
        ]
        samples = [list(map(float, m[4:7])) for m in trajectory if m[1] == "prop"]
        assert (
            len(samples) > 3
            and max(p[2] for p in samples) - min(p[2] for p in samples) > 50
        )
        assert any(m[1] in ("weld", "rest") for m in trajectory)
        assert any("(id g1999001): persistent" in row for row in log.splitlines())
        print("PASS crate flight, landing and remote scrap")
    assert all(
        "utrustning: " + mesh in log
        for mesh in ("SM_Socket_Electrical_Output", "SK_Repair_Tool")
    )
    (source,) = base.rglob("CC_Checkpoint.sav")
    (received,) = base.rglob("migration.sav")
    assert app.digest(source) == app.digest(received)
    print("PASS peer inventory, quest replay, anchored helm timeout and checkpoint")


def test(previous=None, sync=False, guest=None, probe=None):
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
    for src in (root / "mod/Scripts").glob("*.lua"):
        script = win / "ue4ss/Mods/CaretakerCoop/Scripts" / src.name
        if script.resolve() != script or app.digest(script) != app.digest(src):
            raise RuntimeError("Install current scripts before testing")
    peer = (guest or probe)(base) if guest or probe else Peer(base) if sync else None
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

    game_slot = 2 if guest else 1
    try:
        for i in [1, 2]:
            folder, box = app.prepare(
                win if i == game_slot else base / "Win64",
                i,
                world,
                seed if i == 1 else None,
            )
            if i == game_slot:
                game_profile = folder
            else:
                peer_box = box
            p = app.start_bridge(i, "127.0.0.1", box, folder, key, False)
            procs.append((p, box))
            wait(lambda: (box / "ready").exists(), 15)
        print("Prepared copied world", world, flush=True)
        box = peer_box
        app.launch(steam, game_profile, game_slot)
        wait(app.running, 90)
        sent = set()
        records = []
        # tasklist can take hundreds of milliseconds. Poll game lifetime
        # on a separate thread so it cannot stall simulated movement or pong.
        import threading

        ended = threading.Event()

        def watch():
            while not ended.wait(0.5):
                if not app.running():
                    ended.set()

        threading.Thread(target=watch, daemon=True).start()
        while not ended.is_set():
            path = box / "in.msg"
            if path.exists():
                try:
                    lines = path.read_text(errors="replace").splitlines()
                    path.unlink()
                except OSError:
                    continue
                for m in lines:
                    if guest or probe:
                        if m.startswith("2|" if guest else "1|"):
                            peer.observe(m)
                        continue
                    if peer and m.startswith(
                        (
                            "1|pos|",
                            "1|boat|",
                            "1|pinv|",
                            "1|gear|",
                            "1|ping|",
                            "1|prop|",
                            "1|rest|",
                            "1|weld|",
                            "1|gone|",
                        )
                    ):
                        peer.observe(m)
                    if m.startswith(("1|recycle|", "1|questtask|", "1|questdone|")):
                        print("peer received", m, flush=True)
                        records.append(m)
                        (base / "records.txt").write_text("\n".join(records))
            if peer:
                peer.send(box)
                time.sleep(0.005)
                continue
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
        if guest or probe:
            peer.verify()
        elif peer:
            verify_sync(base)
    finally:
        for p, ch in procs:
            (ch / "stop").touch()
            p.wait(8)


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3) or sys.argv[1] != "--steam":
        raise SystemExit(
            "Pass --steam, optionally followed by --sync or a previous quest test folder name"
        )
    if sys.argv[2:] == ["--sync"]:
        test(sync=True)
    else:
        test(sys.argv[2] if len(sys.argv) == 3 else None)
