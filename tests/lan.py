"""Exercise actual TCP, Noise, file IPC, checkpoints and duplicate slots."""

from pathlib import Path
import tempfile, os, time, subprocess, socket, sys, secrets, shutil

binary = Path(
    sys.argv[1] if len(sys.argv) > 1 else "target/debug/caretaker-coop.exe"
).resolve()
key = subprocess.check_output([binary, "key"], text=True).strip()
Path(".local").mkdir(exist_ok=True)
tmp = Path(tempfile.mkdtemp(prefix="cc-", dir=".local"))


def path(i):
    return tmp / "io" / str(i)


def saves(i):
    return tmp / "CaretakerCoop" / str(i) / "Saved" / "SaveGames"


def data():
    return b"\xc1\x83\x2a\x9e" + secrets.token_bytes(200000)


def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return f"127.0.0.1:{s.getsockname()[1]}"


def spawn(i, slot=None, psk=key):
    path(i).mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen(
        [binary, str(slot or i), address, path(i), saves(i).parents[1]],
        env={**os.environ, "CC_KEY": psk},
        stdout=log,
        stderr=log,
    )
    processes[i] = proc
    return proc


def wait(check, timeout=10):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if check():
            return
        for i, p in processes.items():
            assert p.poll() is None, (i, p.returncode)
        time.sleep(0.025)
    raise AssertionError(
        f"wait expired at {check.__code__.co_firstlineno}, log in {tmp}"
    )


def send(i, lines):
    wait(lambda: not (path(i) / "out.msg").exists())
    f = path(i) / "out.tmp"
    f.write_text(lines, encoding="utf-8")
    f.replace(f.with_suffix(".msg"))


def received(i, line):
    f = path(i) / "in.msg"
    if f.exists():
        inbox[i].extend(f.read_text(encoding="utf-8").splitlines())
        f.unlink()
    return line in inbox[i]


def stop(i):
    p = processes.pop(i)
    (path(i) / "stop").touch()
    assert p.wait(4) == 0
    (path(i) / "stop").unlink()


def replay_capture(file):
    """Recreate what guest 2 saw. Inventory and damage apply to that seat alone."""
    host = []
    for line in Path(file).read_text(encoding="utf-8").splitlines():
        _, sender, event = line.split("|", 2)
        if sender == "1" and not event.startswith(("joined|", "left|")):
            host.append(event)
    assert host
    expected = {i: [] for i in (2, 3, 4)}
    batch = []
    for event in host:
        kind = event.split("|", 1)[0]
        dst = (
            2
            if kind in {"pinv", "pinvd", "give", "needmat", "givemat", "npcbite", "swa"}
            else 0
        )
        batch.append(f"{dst}|{event}\n")
        for i in expected:
            if not dst or dst == i:
                expected[i].append("1|" + event)
    # One ordered marker after the capture makes missing events deterministic.
    marker = "doorpos|999999999|replay-end"
    for i in expected:
        received(i, "")
        inbox[i].clear()
    send(1, "".join(batch) + f"0|{marker}\n")
    for i, events in expected.items():
        wait(lambda: received(i, "1|" + marker), 20)
        assert inbox[i] == events + ["1|" + marker], (i, len(inbox[i]), len(events))
    print(
        "PASS capture",
        len(host),
        "events,",
        sum(map(len, expected.values())),
        "ordered deliveries",
    )


address = port()
players = range(1, 5)
processes = {}
inbox = {i: [] for i in players}
seed = data()
saves(1).mkdir(parents=True)
(saves(1) / "CC_World.sav").write_bytes(seed)
log = (tmp / "lan.log").open("wb")
try:
    spawn(1)
    wait(lambda: (path(1) / "ready").exists())
    spawn("bad", 2, "0" * 64)
    time.sleep(0.45)
    assert not (path("bad") / "ready").exists()
    stop("bad")
    for i in (2, 3, 4):
        spawn(i)
    wait(lambda: all((path(i) / "ready").exists() for i in players))
    for i in players:
        assert (saves(i) / "CC_World.sav").read_bytes() == seed
    spawn("duplicate", 2)
    time.sleep(0.45)
    assert not (path("duplicate") / "ready").exists()
    stop("duplicate")
    for i in players:
        send(i, f"0|pos|7|1|2|3|{i}\n")
    for i in players:
        for j in players:
            if i != j:
                wait(lambda: received(i, f"{j}|pos|7|1|2|3|{j}"))
    send(2, "3|pinvd|10|private\n0|exec|1|rejected\n0|doorpos|11|public\n")
    for i in (1, 3, 4):
        wait(lambda: received(i, "2|doorpos|11|public"))
        assert received(i, "2|pinvd|10|private") == (i == 3)
        assert not received(i, "2|exec|1|rejected")
    if len(sys.argv) > 2:
        replay_capture(sys.argv[2])
    check = data()
    (saves(1) / "CC_Checkpoint.sav").write_bytes(check)
    wait(
        lambda: all(
            (path(i) / "migration.sav").read_bytes() == check for i in (2, 3, 4)
        )
    )
    stop(4)
    wait(lambda: received(1, "4|left|0"))
    (path(4) / "ready").unlink()
    spawn(4)
    wait(lambda: (path(4) / "ready").exists())
    assert (saves(4) / "CC_World.sav").read_bytes() == check
    stop(1)
    for i in (2, 3, 4):
        wait(lambda: received(i, "1|left|0"), 18)
    spawn(1)

    # Require a fresh round trip through the restarted host for every guest.
    def roundtrip():
        for i in (2, 3, 4):
            if received(i, "1|pos|701|0|0|0|0"):
                continue
            if received(1, f"{i}|pos|700|1|1|1|1"):
                send(1, f"{i}|pos|701|0|0|0|0")
            else:
                send(i, "1|pos|700|1|1|1|1")
            return False
        return True

    wait(roundtrip, 20)
    send(1, "0|boat|99|test\n")
    for i in (2, 3, 4):
        wait(lambda: received(i, "1|boat|99|test"))
    print(
        "PASS 4 peers, key rejection, duplicate slot, all directions, targeted inventory, checkpoint, rejoin and host restart"
    )
finally:
    for p in processes.values():
        if p.poll() is None:
            p.terminate()
        p.wait()
    log.close()
    print((tmp / "lan.log").read_text()[-800:])
