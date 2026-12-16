"""Three loopback peers for a single isolated host game. Never edits the original profile."""

import collections, math, os, subprocess, sys, time, tempfile, socket
from pathlib import Path

binary = Path("target/release/caretaker-coop.exe").resolve()
base = Path(tempfile.mkdtemp(dir=".local", prefix="fixture-")).resolve()
host = Path(sys.argv[1])
io = Path(sys.argv[2])


def folder(i):
    return io if i == 1 else base / "io" / f"test{i}"


key = subprocess.check_output([binary, "key"], text=True).strip()
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    endpoint = "127.0.0.1:" + str(sock.getsockname()[1])
procs = []
stats = collections.Counter()
log = (base / "network.log").open("wb")
try:
    for i in range(1, 5):
        profile = host if i == 1 else base / "CaretakerCoop" / f"test{i}"
        f = folder(i)
        f.mkdir(parents=True, exist_ok=True)
        for name in ["stop", "ready", "in.msg", "out.msg"]:
            (f / name).unlink(missing_ok=True)
        procs.append(
            subprocess.Popen(
                [binary, str(i), endpoint, f, profile],
                env={**os.environ, "CC_KEY": key},
                stdout=log,
                stderr=log,
            )
        )
        time.sleep(0.15)
    print(base, flush=True)
    capture = (base / "capture.txt").open("w", encoding="utf-8")
    t0 = time.monotonic()
    pose = None
    n = 0
    while time.monotonic() - t0 < 140 and not (base / "finish").exists():
        for i in (2, 3, 4):
            f = folder(i) / "in.msg"
            if not f.exists():
                continue
            for line in f.read_text(encoding="utf-8").splitlines():
                m = line.split("|")
                if m[0] == "1":
                    if i == 2:
                        stats[m[1]] += 1
                        print(
                            f"{time.monotonic()-t0:.3f}|{line}",
                            file=capture,
                            flush=True,
                        )
                    if m[1] == "pos":
                        pose = list(map(float, m[3:7]))
                        deck = m[7] if len(m) > 7 else ""
            f.unlink()
        if pose:
            n += 1
            x, y, z, yaw = pose
            a = math.radians(yaw)
            for i in (2, 3, 4):
                f = folder(i) / "out.msg"
                if f.exists():
                    continue
                side = (i - 3) * 160 + math.sin(n / 16) * 45
                px = x + 300 * math.cos(a) - side * math.sin(a)
                py = y + 300 * math.sin(a) + side * math.cos(a)
                data = f"0|pos|{n}|{px:.1f}|{py:.1f}|{z:.1f}|{yaw+180:.1f}|{deck}\n0|anim|{n}|0|{int(-56*math.cos(n/16))}|0|-|0\n"
                if n % 100 == 1:
                    data += f"1|pinv|{n}||\n"
                f.with_suffix(".tmp").write_text(data)
                f.with_suffix(".tmp").replace(f)
            if n % 60 == 1:
                (base / "results.txt").write_text(str((pose, n, stats)))
        time.sleep(0.05)
finally:
    for p in procs:
        if p.poll() is None:
            p.terminate()
        p.wait()
    log.close()
    print(stats)
