"""Exercise a single real game's backpack using a scripted guest in a disposable profile."""

import time, sys, math, re
from pathlib import Path

io = Path(sys.argv[1])
assert re.fullmatch("crew_[a-f0-9]{16}_2", io.name) and io.parent.name == "io"
assert (io / "ready").exists() and not (io / "game.status").exists()
item = "/Game/Data/Assets/Materials/DA_Material_Copper.DA_Material_Copper"
n = 0
pose = None
phase = 0


def send(s):
    f = io / "out.msg"
    if f.exists():
        return False
    f.with_suffix(".tmp").write_text(s, encoding="utf-8")
    f.with_suffix(".tmp").replace(f)
    return True


start = time.monotonic()
while time.monotonic() - start < 38:
    n += 1
    msg = io / "in.msg"
    if msg.exists():
        lines = msg.read_text(encoding="utf-8").splitlines()
        msg.unlink()
        for row in lines:
            p = row.split("|")
            if p[1] == "pos":
                pose = p
            elif p[1] == "pinv":
                items = dict(x.rsplit("=", 1) for x in p[3].split(";") if "=" in x)
                count = int(items.get(item, 0))
                print("inventory", count, flush=True)
                if phase == 0 and count >= 2:
                    original = count
                    phase = 1
                elif phase == 2 and count == original - 1:
                    phase = 3
                elif phase == 4 and count == original:
                    print("PASS copper deducted and restored", flush=True)
                    sys.exit(0)
    if pose:
        x, y, z, yaw = map(float, pose[3:7])
        angle = math.radians(yaw)
        payload = f"0|pos|{n}|{x+220*math.cos(angle)}|{y+220*math.sin(angle)}|{z}|{yaw+180}|{pose[7]}\n0|anim|{n}|0|0|0|-|0\n"
        if phase in (1, 3):
            payload += f"1|pinvd|{n}|{item}={-1 if phase==1 else 1}|\n"
        if send(payload) and phase in (1, 3):
            phase += 1
    time.sleep(0.06)
raise TimeoutError(phase)
