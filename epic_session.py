"""EOS worker. Only the authenticated peer-to-peer SDK communicates off-machine."""

import os, subprocess, sys, time, threading, socket
from pathlib import Path
from epic_pipe import Pipe
import epic_sdk


def endpoint():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()


def verify(root):
    epic_sdk.settings(root / "client.dat")
    if not (root / epic_sdk.DLL).is_file():
        raise ValueError("The Epic SDK runtime is missing from this profile.")


def launch(
    slot,
    remote,
    channel,
    folder,
    key,
    script,
    flags,
    migrate=False,
    probe=False,
    title="",
    direct=False,
):
    exe = (
        [sys.executable]
        if getattr(sys, "frozen", False)
        else [sys.executable, str(script)]
    )
    with (folder / "bridge.log").open("ab") as log:
        return subprocess.Popen(
            exe
            + [
                "--epic-probe" if probe else "--epic-worker",
                str(slot),
                str(channel),
                str(folder),
                remote or "-",
            ],
            creationflags=flags,
            env={
                **os.environ,
                "CC_KEY": key,
                "CC_MIGRATION": str(int(migrate)),
                "CC_TITLE": title,
                "CC_DIRECT": "1" if direct and not title else "0",
            },
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=log,
        )


def run(
    bridge,
    config,
    slot,
    remote,
    channel,
    folder,
    key,
    radio,
    stop,
    flags=0,
    migrate=False,
    probe=False,
    title="",
):
    pipe = proc = None
    try:
        uid = radio.start(key, remote)
        if stop.is_set() or (channel / "stop").exists():
            return
        pipe = Pipe(radio, endpoint() if slot == 1 else ("127.0.0.1", 0), remote)
        proc = subprocess.Popen(
            [bridge, str(slot), f"127.0.0.1:{pipe.local[1]}", channel, folder],
            env={
                **os.environ,
                "CC_KEY": key,
                "CC_MIGRATION": str(int(migrate)),
                "CC_PROBE": str(int(probe)),
                "CC_EPIC_ID": uid,
            },
            stdin=subprocess.DEVNULL,
            creationflags=flags,
        )
        if probe:
            while (
                not stop.is_set()
                and not (channel / "stop").exists()
                and proc.poll() is None
            ):
                pipe.step()
                time.sleep(0.0015)
            if proc.poll() != 0:
                raise RuntimeError("Backup has not authenticated yet")
            for peer in list(pipe.links):
                pipe.drop(peer)
            for _ in range(40):
                radio.tick()
                time.sleep(0.005)
            return
        if title and slot == 1:
            radio.publish(title, folder.name.split("_")[1], key, channel)
        last_route = None
        tmp = channel / "epic.tmp"
        tmp.write_text(uid, encoding="ascii")
        tmp.replace(channel / "epic.user")
        while not stop.is_set() and not (channel / "stop").exists():
            if proc.poll() is not None:
                if (channel / "retired").exists() or (channel / "transition").exists():
                    return
                raise RuntimeError("The local bridge exited")
            pipe.step()
            if isinstance(radio, epic_sdk.Radio):
                routes = set()
                for peer in pipe.links:
                    if peer in radio.direct_peers:
                        routes.add("Direct")
                    elif peer in radio.relay_peers:
                        routes.add("Relay")
                route = " + ".join(sorted(routes)) or "Connecting"
                if route != last_route:
                    try:
                        tmp.write_text(route, encoding="ascii")
                        tmp.replace(channel / "epic.route")
                        last_route = route
                    except OSError:
                        pass
            time.sleep(0.0015)
        # Rust sends its last authenticated handoff or resignation on stop.
        # Keep draining TCP and ticking EOS until those packets leave.
        if migrate and not stop.is_set():
            end = time.monotonic() + 1.5
            while time.monotonic() < end:
                pipe.step()
                time.sleep(0.003)
    finally:
        if proc and proc.poll() is None:
            if probe:
                proc.terminate()
            else:
                (channel / "stop").touch()
            try:
                proc.wait(3)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait()
        if pipe:
            pipe.close()
        radio.close()


def worker(bridge, profiles, binary, flags, args, probe=False):
    import re

    slot, channel, folder, remote = args
    slot = int(slot)
    channel, folder = Path(channel), Path(folder)
    name = folder.name
    if not re.fullmatch("crew_[a-f0-9]{16}_[1234]", name) or int(name[-1]) != slot:
        raise ValueError("Invalid Epic profile")
    if (
        channel.resolve() != binary.resolve() / "ue4ss/Mods/CaretakerCoop/io" / name
        or folder.resolve() != profiles.resolve() / name
    ):
        raise ValueError("Unexpected Epic profile location")
    if (slot == 1 and (remote != "-" or probe)) or (
        slot != 1 and not re.fullmatch("[a-f0-9]{32}", remote)
    ):
        raise ValueError("Invalid Epic endpoint")
    stop = threading.Event()

    def monitor():
        while not stop.wait(3):
            try:
                age = time.time() - (channel / "epic.alive").stat().st_mtime
            except FileNotFoundError:
                age = 100
            if age > 60:
                stop.set()

    threading.Thread(target=monitor, daemon=True).start()
    try:
        config = profiles / "Epic"
        if epic_sdk.bundled().is_file():
            epic_sdk.install_runtime(config)
        verify(config)
        api = epic_sdk.Radio(config)
        api.allow_direct = os.getenv("CC_DIRECT") == "1" and not os.getenv("CC_TITLE")
        run(
            bridge,
            config,
            slot,
            None if slot == 1 else remote,
            channel,
            folder,
            os.environ["CC_KEY"],
            api,
            stop,
            flags,
            migrate=os.environ.get("CC_MIGRATION") == "1",
            probe=probe,
            title=os.environ.get("CC_TITLE", ""),
        )
    except Exception as exc:
        # Never log configuration values or invite codes.
        code = (
            str(exc)
            if isinstance(exc, (RuntimeError, TimeoutError))
            else type(exc).__name__
        )
        if not probe:
            (channel / "epic.error").write_text(code[:180], encoding="utf-8")
        raise SystemExit(1) from None
