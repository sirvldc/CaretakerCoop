"""Starts loopback networking only, for isolated game profiles. No Steam credentials needed."""

import tempfile, subprocess, socket, os, time, sys, secrets
from pathlib import Path

binary = Path("target/release/caretaker-coop.exe").resolve()
base = Path(tempfile.mkdtemp(dir=".local", prefix="dual-")).resolve()
print(base, flush=True)
key = secrets.token_hex(32)
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    endpoint = "127.0.0.1:" + str(sock.getsockname()[1])
profiles = Path(os.environ["USERPROFILE"]) / "AppData/Local/CaretakerCoop"
children = []
try:
    for i, win in enumerate(sys.argv[1:], 1):
        io = Path(win) / "ue4ss/Mods/CaretakerCoop/io" / f"test{i}"
        io.mkdir(exist_ok=True, parents=True)
        for f in ("stop", "ready", "out.msg", "in.msg", "game.status"):
            (io / f).unlink(missing_ok=True)
        with (base / f"node{i}.log").open("wb") as stream:
            child = subprocess.Popen(
                [binary, str(i), endpoint, io, profiles / f"test{i}"],
                env={**os.environ, "CC_KEY": key},
                stdout=stream,
                stderr=stream,
            )
        children.append(child)
        for _ in range(200):
            if (io / "ready").exists():
                break
            if child.poll() is not None:
                raise RuntimeError("bridge failed")
            time.sleep(0.05)
        else:
            raise TimeoutError("no checkpoint")
    (base / "online").touch()
    for _ in range(900):
        if (base / "finish").exists():
            break
        if any(c.poll() != None for c in children):
            raise RuntimeError("disconnected bridge")
        time.sleep(1)
finally:
    for child in children:
        if child.poll() is None:
            child.terminate()
        child.wait()
