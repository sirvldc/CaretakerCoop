"""Run the actual Steam guest against a scripted host in an isolated LAN world."""

import math, sys, time
from quest_world import test, app as launcher


class Host:
    def __init__(self, base):
        self.base = base
        self.pose = self.start = self.token = None
        self.seq = 20
        self.last = 0
        self.steps = set()
        self.deck_origin = None
        self.next_check = 0
        self.log = launcher.detect()[1] / "ue4ss/UE4SS.log"

    def observe(self, m):
        _, kind, _, *v = m.split("|")
        if kind == "cline":
            with (self.base / "cables.txt").open("a") as out:
                print(v[1], file=out)
        if kind == "ping":
            self.token = v[0]
        if kind == "pos" and not self.pose and v[4]:
            self.pose = v[:5]
            self.start = time.monotonic()

    def send(self, box):
        t = time.monotonic()
        if not self.pose or t - self.last < 0.05 or (box / "out.msg").exists():
            return
        self.last = t
        elapsed = t - self.start
        messages = []

        def emit(kind, *args):
            self.seq += 1
            messages.append("|".join(map(str, [2, kind, self.seq, *args])))

        x, y, z, yaw, deck = self.pose
        x, y, z, yaw = map(float, (x, y, z, yaw))
        a = math.radians(yaw)
        x, y = x + 340 * math.cos(a), y + 340 * math.sin(a)
        emit("pos", x, y, z, yaw + 180, deck, round(elapsed, 3), "")
        if self.token:
            emit("pong", self.token, "Skipper")
            self.token = None
        if elapsed > 38 and not self.deck_origin and t > self.next_check:
            self.next_check = t + 0.25
            rows = self.log.read_text(errors="ignore").splitlines()
            for row in reversed(rows):
                if "[CaretakerCoop] menu deck " + deck + " " in row:
                    self.deck_origin = list(
                        map(float, row.split("menu deck ")[1].split()[1:])
                    )
                    self.move_at = t
                    break
        if self.deck_origin:
            bx, by, bz, pitch, heading, roll = self.deck_origin
            # A small, reversible displacement on the isolated copy only.
            u = min(1.0, (t - self.move_at) / 6)
            emit(
                "boat",
                deck,
                bx + 75 * (1 - math.cos(u * math.tau)),
                by,
                bz,
                pitch,
                heading,
                roll,
                0,
                0,
                0,
                0,
                1,
                1,
                round(elapsed, 3),
                0,
                0,
                1,
                "",
            )
            if u >= 1:
                self.steps.add("sailed")
        if elapsed < 10:
            emit(
                "npc",
                "id8888000",
                "/Game/Blueprints/AI/Characters/Shark/BP_NPC_Shark.BP_NPC_Shark_C",
                116800,
                83600,
                -450,
                0,
                0,
                round(elapsed, 3),
                "",
                0,
            )
            emit("npcs", "id8888000")
        elif "retire" not in self.steps:
            emit("npcs", "")
            self.steps.add("retire")
        if 3 < elapsed < 16:
            emit(
                "cline",
                "p/Game/CoopTest.MissingBatteryLead",
                "backB" if elapsed < 7 else "handB" if elapsed < 12 else "ground",
                deck,
                x + 50,
                y + 150,
                z - 80,
                x,
                y,
                z - 82,
            )
        if 17 < elapsed < 26:
            emit(
                "prop",
                "uh908",
                x - 40,
                y,
                z + 22,
                0,
                0,
                0,
                deck,
                round(elapsed, 3),
                "@BP_DynamicMeshActor_C@DA_Memory_BasketBall",
                115440,
                82230,
                490,
            )
        elif elapsed >= 26 and "throw" not in self.steps:
            emit("letgo", "uh908", 0, -400, 90)
            self.steps.add("throw")
        if elapsed > 32 and "scrap" not in self.steps:
            emit("gone", "uh908")
            self.steps.add("scrap")
        for sec in (5, 15, 28):
            if elapsed > sec and str(sec) not in self.steps:
                emit(
                    "cargo",
                    "h777999",
                    "DA_ItemLoot_CrateSmall",
                    deck,
                    x + 50,
                    y + 155,
                    z - 60,
                    0,
                    0,
                    0,
                )
                self.steps.add(str(sec))
        if elapsed > 37 and "done" not in self.steps:
            emit("gone", "h777999")
            self.steps.add("done")
        tmp = box / "out.part"
        tmp.write_text("\n".join(messages) + "\n")
        tmp.replace(box / "out.msg")
        (self.base / "steps.txt").write_text(" ".join(sorted(self.steps)))

    def verify(self):
        log = (self.base / "result.log").read_text(errors="replace")
        assert "done" in self.steps
        if self.deck_origin:
            import re

            distances = re.findall(r"deck motion ([\d.]+) cm, error ([\d.]+) cm", log)
            assert "sailed" in self.steps and any(
                float(d) > 250 and float(err) < 2 for d, err in distances
            ), distances
            print("PASS menu deck motion and residual error in cm", distances)
        if (self.base / "cables.txt").exists():
            seen = set((self.base / "cables.txt").read_text().split())
            assert ("handB" in seen or "handA" in seen) and "ground" in seen, seen
            print("PASS physical cable at scripted host", seen)
        for line in (
            "npc: mirrored id8888000 at host coordinates",
            "npc: retired id8888000",
            "visual cable for seat 1",
            "memory: requested missing DA_Memory_BasketBall uh908",
            "throw uh908 from seat 1",
            "cargo: requested missing DA_ItemLoot_CrateSmall h777999",
            "id h777999): persistent",
        ):
            assert line in log, line
        assert log.count("= deras h777999)") == 1
        for line in (
            "[CaretakerCoop] error ",
            "cable view:",
            "cable sample:",
            "movement error",
        ):
            assert line not in log, line
        print(
            "PASS Steam guest shark creation and retirement, cable visual, basketball throw and crate recovery"
        )


if __name__ == "__main__":
    if sys.argv[1:] != ["--steam"]:
        raise SystemExit("Use --steam with Voyage closed.")
    test(guest=Host)
