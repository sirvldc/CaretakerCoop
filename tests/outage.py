"""Interrupt an established encrypted stream between two live processes."""

import os, subprocess, secrets, socket, tempfile, sys, threading, select, time
from pathlib import Path

binary = Path(
    sys.argv[1] if len(sys.argv) > 1 else "target/debug/caretaker-coop.exe"
).resolve()
Path(".local").mkdir(exist_ok=True)
base = Path(tempfile.mkdtemp(dir=".local", prefix="outage-"))


def listen():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    s.listen()
    return s


def endpoint(s):
    return "127.0.0.1:" + str(s.getsockname()[1])


relay = listen()
with listen() as s:
    target = s.getsockname()
    remote = endpoint(s)
drop = threading.Event()


def conduit():
    while True:
        a, _ = relay.accept()
        with a, socket.create_connection(target) as b:
            while not drop.is_set():
                ready, _, _ = select.select([a, b], [], [], 0.02)
                try:
                    for sock in ready:
                        data = sock.recv(65536)
                        if not data:
                            raise EOFError
                        (a if sock is b else b).sendall(data)
                except (EOFError, OSError):
                    break
            drop.clear()


threading.Thread(target=conduit, daemon=True).start()
key = secrets.token_hex(32)
children = []
inbox = {1: [], 2: []}


def path(i):
    return base / "io" / str(i)


def expect(i, value):
    end = time.monotonic() + 14
    f = path(i) / "in.msg"
    while time.monotonic() < end:
        assert all(p.poll() is None for p in children)
        if f.exists():
            inbox[i].extend(f.read_text().splitlines())
            f.unlink()
        if value in inbox[i]:
            return
        time.sleep(0.02)
    raise AssertionError((value, inbox))


def send(i, data):
    f = path(i) / "out.tmp"
    f.write_text(data + "\n")
    f.replace(f.with_suffix(".msg"))


try:
    for i, addr in [(1, remote), (2, endpoint(relay))]:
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
    if os.name == "nt":
        # A regular Python file handle on Windows disallows deleting the file.
        # Queue a complete message and hold the handle past several bridge ticks.
        with (path(2) / "out.msg").open("xb") as locked:
            # A directory notification may arrive before the first byte.
            # The consumer must wait for the producer to finish writing.
            time.sleep(0.055)
            locked.write(b"1|doorpos|12|held\n")
            locked.flush()
            time.sleep(0.10)
        expect(1, "2|doorpos|12|held")
    send(2, "1|pinvd|1|before")
    expect(1, "2|pinvd|1|before")
    drop.set()
    expect(1, "2|left|0")
    expect(2, "1|left|0")
    send(1, "0|doorpos|4|door|0.75")
    send(2, "1|pinvd|2|during")
    expect(1, "2|pinvd|2|during")
    expect(2, "1|doorpos|4|door|0.75")
    send(2, "1|pinvd|3|after")
    expect(1, "2|pinvd|3|after")
    if os.name == "nt":
        assert inbox[1].count("2|doorpos|12|held") == 1
        print("PASS Windows mailbox held open 100 ms, delivered once")
    assert [s for s in inbox[1] if "|pinvd|" in s] == [
        "2|pinvd|1|before",
        "2|pinvd|2|during",
        "2|pinvd|3|after",
    ]
    print("PASS events sent during outage delivered once, in order, both directions")
finally:
    for p in children:
        if p.poll() is None:
            p.terminate()
        p.wait()
