"""Measure mailbox round-trip on loopback. Excludes the game and EOS."""

import os, subprocess, secrets, socket, tempfile, sys, time, statistics
from pathlib import Path

binary = Path(
    sys.argv[1] if len(sys.argv) > 1 else "target/release/caretaker-coop.exe"
).resolve()
Path(".local").mkdir(exist_ok=True)
workspace = tempfile.TemporaryDirectory(dir=".local", prefix="latency-")
base = Path(workspace.name)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    remote = "127.0.0.1:" + str(s.getsockname()[1])

key = secrets.token_hex(32)
children = []
inbox = {1: [], 2: []}
burst = 48 if "--burst" in sys.argv else 1


def path(i):
    return base / "io" / str(i)


def expect(i, value):
    end = time.monotonic() + 14
    f = path(i) / "in.msg"
    while time.monotonic() < end:
        assert all(p.poll() is None for p in children)
        if f.exists():
            try:
                lines = f.read_text().splitlines()
                f.unlink()
            except (FileNotFoundError, PermissionError):
                time.sleep(0.001)
                continue
            inbox[i].extend(lines)
        if value in inbox[i]:
            return
        time.sleep(0.0005)
    raise AssertionError((value, inbox))


def send(i, data):
    f = path(i) / "out.tmp"
    f.write_text(data + "\n")
    f.replace(f.with_suffix(".msg"))


try:
    for i, addr in [(1, remote), (2, remote)]:
        folder = base / "CaretakerCoop" / str(i)
        (folder / "Saved/SaveGames").mkdir(parents=True)
        if i == 1:
            (folder / "Saved/SaveGames/CC_World.sav").write_bytes(
                b"\xc1\x83\x2a\x9e" + secrets.token_bytes(2000)
            )
        children.append(
            subprocess.Popen(
                [binary, str(i), addr, path(i), folder],
                env={**os.environ, "CC_KEY": key},
            )
        )
        time.sleep(0.2)
    expect(1, "2|joined|0")
    expect(2, "1|joined|0")
    samples = []
    for i in range(110):
        poses = [f"pos|{i*burst+j+1}|100|200|300|90|boat1" for j in range(burst)]
        batch = "\n".join("0|" + pose for pose in poses)
        for messages in inbox.values():
            messages.clear()
        start = time.perf_counter()
        send(1, batch)
        expect(2, "1|" + poses[-1])
        send(2, batch)
        expect(1, "2|" + poses[-1])
        ms = 1000 * (time.perf_counter() - start)
        for src, dst in [(1, 2), (2, 1)]:
            assert inbox[dst] == [f"{src}|{pose}" for pose in poses]
        if i >= 10:
            samples.append(ms)
    print(
        f"PASS {len(samples)} loopback RTTs ({burst} frames each way), median {statistics.median(samples):.2f} ms, p95 {sorted(samples)[94]:.2f} ms"
    )
finally:
    for p in children:
        if p.poll() is None:
            (path(children.index(p) + 1) / "stop").touch()
        try:
            p.wait(5)
        except subprocess.TimeoutExpired:
            p.terminate()
            p.wait()
    workspace.cleanup()
