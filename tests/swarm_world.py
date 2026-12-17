"""Exercise native swarm tracking and kill confirmation in a copied Steam host world."""

import sys
import time
from quest_world import Peer, test


class Guest(Peer):
    target = None
    samples = 0

    def observe(self, m):
        _, kind, _, *fields = m.split("|")
        if kind in ("pos", "ping") and (kind == "ping" or not self.pose):
            super().observe(m)
        if kind == "swn" and "Growth_" in fields[1] and not self.target:
            self.target = [fields[0], fields[13]]
            self.steps.add("tracked")
        if self.target and kind == "swp":
            if any(
                row.startswith(self.target[0] + "=")
                and row.endswith("," + self.target[1])
                for row in fields[0].split(";")
            ):
                if "confirmed" not in self.steps:
                    self.samples += 1
        if self.target and kind == "swd" and fields[:2] == self.target:
            self.steps.add("confirmed" if "sent" in self.steps else "premature")
        if kind in ("swa", "swd", "swn", "swp"):
            with (self.base / "swarm.txt").open("a") as out:
                print(m, file=out)

    def send(self, box):
        t = time.monotonic()
        if (
            not self.pose
            or (self.last and t - self.last < 0.05)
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
        emit(0, "pos", float(x) + 220, y, z, yaw, deck, round(elapsed, 3), "")
        if self.token:
            emit(1, "pong", self.token, "Guest")
            self.token = None
        if (
            elapsed > 9
            and self.target
            and self.samples >= 2
            and "sent" not in self.steps
        ):
            for _ in range(2):
                emit(1, "swk", *self.target)
            self.steps.add("sent")
        if "confirmed" in self.steps and "late" not in self.steps:
            emit(1, "swk", *self.target)
            self.steps.add("late")
        tmp = box / "out.part"
        tmp.write_text("\n".join(messages) + "\n")
        tmp.replace(box / "out.msg")
        (self.base / "steps.txt").write_text(
            f"{self.target} {self.samples} {sorted(self.steps)}"
        )

    def verify(self):
        log = (self.base / "result.log").read_text(errors="ignore")
        assert self.steps == {"tracked", "sent", "confirmed", "late"}, self.steps
        assert log.count("swarm: guest kill request " + self.target[0] + "\n") == 1
        assert f"swarm: confirmed {self.target[0]} lifetime {self.target[1]} by " in log
        assert "swarm: removal unconfirmed" not in log
        assert "swk=3" in log and "[CaretakerCoop] error " not in log
        print(
            "PASS Steam host confirmed guest swarm kill, ignored duplicate and late request"
        )


if __name__ == "__main__":
    if sys.argv[1:] != ["--steam"]:
        raise SystemExit("Use --steam with Voyage closed.")
    test(probe=Guest)
