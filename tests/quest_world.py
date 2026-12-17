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

    def observe(self, m):
        _, kind, _, *fields = m.split("|")
        if kind == "pos" and not self.pose and not fields[4]:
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
            or (self.last and t - self.last < 0.25)
            or (box / "out.msg").exists()
        ):
            return
        self.last = t
        elapsed = t - self.start
        messages = []

        def emit(dst, kind, *args):
            self.seq += 1
            messages.append("|".join(map(str, [dst, kind, self.seq, *args])))

        x, y, z, yaw, _ = self.pose
        emit(0, "pos", float(x) + 160, y, z, yaw, "")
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
        (self.base / "steps.txt").write_text(" ".join(sorted(self.steps)))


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
    assert log.count("Rags_to_Riches task 1 requested: true") == 1
    assert "questtask=2" in log and "givemat=1" in log and "pinvd=2" in log
    assert "inga uppdateringar" in log and "checkpoint request true" in log
    assert not any("[CaretakerCoop] error " in m for m in log.splitlines())
    (source,) = base.rglob("CC_Checkpoint.sav")
    (received,) = base.rglob("migration.sav")
    assert app.digest(source) == app.digest(received)
    print("PASS peer inventory, quest replay, anchored helm timeout and checkpoint")


def test(previous=None, sync=False):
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
    peer = Peer(base) if sync else None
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
                    if peer and m.startswith(("1|pos|", "1|boat|", "1|pinv|")):
                        peer.observe(m)
                    if m.startswith(("1|recycle|", "1|questtask|", "1|questdone|")):
                        print("peer received", m, flush=True)
                        records.append(m)
                        (base / "records.txt").write_text("\n".join(records))
            if peer:
                peer.send(box)
                time.sleep(0.05)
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
        if peer:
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
