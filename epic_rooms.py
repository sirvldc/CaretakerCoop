"""Epic lobby directory. Only a public room label and random nonce are advertised.
The actual seat, world and Noise key are granted separately over EOS P2P.
"""

import ctypes as c
import re, secrets, time
from pathlib import Path
from epic_sdk import I, P, S, U, ref, record, checked, Result

BUCKET = b"CaretakerCoop-415-27464364"
TITLE = re.compile(r"[A-Za-z0-9][A-Za-z0-9 _.-]{0,19}")
USER = re.compile("[0-9a-f]{32}")


def label(room):
    if not re.fullmatch("cc04[0-9a-f]{18,56}", room):
        return None
    try:
        title = bytes.fromhex(room[20:]).decode("ascii")
    except ValueError:
        return None
    return title if TITLE.fullmatch(title) else None


def identifier(title):
    if not TITLE.fullmatch(title):
        raise ValueError(
            "Use 1–20 letters, digits, spaces, dots, dashes or underscores for the room."
        )
    return "cc04" + secrets.token_hex(8) + title.encode("ascii").hex()


Create = record(
    "CreateLobby",
    [
        ("api", I),
        ("local", P),
        ("size", U),
        ("permission", I),
        ("presence", I),
        ("invites", I),
        ("bucket", S),
        ("no_migration", I),
        ("rtc", I),
        ("rtc_options", P),
        ("room", S),
        ("by_id", I),
        ("reinvite", I),
        ("platforms", P),
        ("count", U),
        ("optout", I),
        ("rtc_action", I),
    ],
)
Destroy = record("DestroyLobby", [("api", I), ("local", P), ("room", S)])
Search = record("Search", [("api", I), ("count", U)])
Attr = record("Attr", [("api", I), ("name", S), ("value", S), ("type", I)])
Parameter = record(
    "Parameter", [("api", I), ("data", c.POINTER(Attr)), ("comparison", I)]
)
Find = record("Find", [("api", I), ("local", P)])
Info = record(
    "Info",
    [
        ("api", I),
        ("room", S),
        ("owner", P),
        ("permission", I),
        ("available", U),
        ("size", U),
        ("invites", I),
        ("bucket", S),
    ],
)


class Directory:
    def __init__(self, radio):
        self.r = radio
        self.room = None
        sdk = radio.sdk

        def fn(name, result, *args):
            f = getattr(sdk, "EOS_" + name)
            f.argtypes = args
            f.restype = result
            setattr(self, name, f)

        fn("Platform_GetLobbyInterface", P, P)
        for name in ("Lobby_CreateLobby", "Lobby_DestroyLobby", "LobbySearch_Find"):
            fn(name, None, P, P, P, P)
        for name in (
            "Lobby_CreateLobbySearch",
            "LobbySearch_CopySearchResultByIndex",
            "LobbyDetails_CopyInfo",
        ):
            fn(name, I, P, P, P)
        fn("LobbySearch_SetParameter", I, P, P)
        fn("LobbySearch_GetSearchResultCount", U, P, P)
        for name in (
            "LobbySearch_Release",
            "LobbyDetails_Release",
            "LobbyDetails_Info_Release",
        ):
            fn(name, None, P)
        self.api = self.Platform_GetLobbyInterface(radio.platform)
        if not self.api:
            raise RuntimeError("Lobby service unavailable")

    def call(self, op, handle, opts, timeout=22):
        done = []
        cb = self.r.callback(Result, lambda ptr: done.append(ptr.contents.code))
        getattr(self, op)(handle, ref(opts), None, cb)
        deadline = time.monotonic() + timeout
        while not done:
            if time.monotonic() > deadline:
                raise TimeoutError("Epic lobby request timed out")
            self.r.tick()
            time.sleep(0.007)
        if op == "LobbySearch_Find" and done[0] == 18:
            return False
        checked(done[0], op)
        return True

    def advertise(self, title):
        room = identifier(title)
        self.call(
            "Lobby_CreateLobby",
            self.api,
            Create(10, self.r.local, 4, 0, 0, 0, BUCKET, 1, 0, None, room.encode()),
        )
        self.room = room
        return room

    def close(self):
        if self.room:
            self.call(
                "Lobby_DestroyLobby",
                self.api,
                Destroy(1, self.r.local, self.room.encode()),
                4,
            )
            self.room = None

    def find(self):
        query = P()
        checked(
            self.Lobby_CreateLobbySearch(self.api, ref(Search(1, 100)), ref(query)),
            "lobby search",
        )
        try:
            bucket = Attr(1, b"bucket", BUCKET, 3)
            checked(
                self.LobbySearch_SetParameter(
                    query, ref(Parameter(1, c.pointer(bucket), 0))
                ),
                "filter rooms",
            )
            if not self.call("LobbySearch_Find", query, Find(1, self.r.local)):
                return []
            rows = []
            for idx in range(self.LobbySearch_GetSearchResultCount(query, ref(I(1)))):
                detail = P()
                if self.LobbySearch_CopySearchResultByIndex(
                    query, ref(Search(1, idx)), ref(detail)
                ):
                    continue
                try:
                    info = c.POINTER(Info)()
                    if self.LobbyDetails_CopyInfo(detail, ref(I(1)), ref(info)):
                        continue
                    try:
                        data = info.contents
                        if (
                            data.bucket != BUCKET
                            or data.permission
                            or not data.owner
                            or not data.room
                        ):
                            continue
                        room = data.room.decode("ascii", "replace")
                        name = label(room)
                        if name and data.owner != self.r.local:
                            rows.append([name, self.r.name(data.owner), room])
                    finally:
                        self.LobbyDetails_Info_Release(info)
                finally:
                    self.LobbyDetails_Release(detail)
            return sorted(rows)
        finally:
            self.LobbySearch_Release(query)


import hashlib, json, os, subprocess, sys
import epic_sdk as sdk
import epic_pipe


def entry_key(room):
    if not label(room):
        raise ValueError("Invalid room")
    return hashlib.sha256(("CC4/access/" + room).encode()).hexdigest()


class Seats:
    """Serialize simultaneous joins while each guest launches the bridge."""

    def __init__(self, world, key, channel):
        self.world, self.key, self.channel = world, key, channel
        self.pending = {}

    def answer(self, peer, data):
        if len(data) != 21 or not data.startswith(b"JOIN4"):
            return None
        now = time.monotonic()
        try:
            busy = (self.channel / "network.status").read_text().strip().split(",")
        except OSError:
            busy = []
        self.pending = {
            who: (slot, expiry)
            for who, (slot, expiry) in self.pending.items()
            if expiry > now and str(slot) not in busy
        }
        taken = {s for s, _ in self.pending.values()}
        prefix = b"SEAT4" + data[5:]
        if peer not in self.pending:
            seat = next(
                (x for x in range(2, 5) if x not in taken and str(x) not in busy), None
            )
            if seat is None:
                return prefix + b"0"
            self.pending[peer] = (seat, now + 45)
        seat = self.pending[peer][0]
        return prefix + str(seat).encode() + bytes.fromhex(self.world + self.key)


def reserve(r, owner):
    nonce = secrets.token_bytes(16)
    until = time.monotonic() + 15
    retry = 0
    while time.monotonic() < until:
        r.tick()
        if time.monotonic() > retry:
            if r.send(owner, b"JOIN4" + nonce):
                retry = time.monotonic() + 2
        event = r.recv()
        if event and event[0] == owner and event[1].startswith(b"SEAT4" + nonce):
            body = event[1][21:]
            if body == b"0":
                raise RuntimeError(
                    "The game is full. Refresh and choose a different room."
                )
            if len(body) == 41 and body[:1] in (b"2", b"3", b"4"):
                return [
                    int(body[:1]),
                    epic_pipe.invite(owner, body[1:9].hex(), body[9:].hex()),
                ]
        time.sleep(0.007)
    raise RuntimeError("Host unavailable. Refresh to see active games.")


def query_worker(root, args):
    nonce, *dest = args
    if not re.fullmatch("[a-f0-9]{32}", nonce) or len(dest) not in (0, 2):
        raise SystemExit(2)
    result = root / (nonce + ".reply")
    radio = None
    try:
        try:
            client = sdk.settings(root / "client.dat")
            sdk.install_runtime(root)
            radio = sdk.Radio(root)
            if dest:
                owner, room = dest
                if not USER.fullmatch(owner):
                    raise ValueError("Invalid room host")
                radio.start(entry_key(room), owner, client=client)
                value = reserve(radio, owner)
            else:
                radio.start(secrets.token_hex(32), client=client)
                value = Directory(radio).find()
            response = {"result": value}
        finally:
            if radio:
                radio.close()
    except Exception as exc:
        response = {
            "error": (
                str(exc)
                if isinstance(exc, (ValueError, RuntimeError, TimeoutError))
                else "Epic unavailable. Check your internet connection and retry."
            )
        }
    with result.open("xb") as f:
        f.write(sdk.protect(json.dumps(response).encode()))


def query(profiles, script, flags, dest=()):
    root = profiles / "Epic"
    root.mkdir(exist_ok=True, parents=True)
    nonce = secrets.token_hex(16)
    result = root / (nonce + ".reply")
    exe = (
        [sys.executable]
        if getattr(sys, "frozen", False)
        else [sys.executable, str(script)]
    )
    try:
        subprocess.run(
            exe + ["--rooms", nonce, *dest],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=flags,
            timeout=185,
            check=True,
        )
        reply = json.loads(sdk.protect(result.read_bytes(), True))
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return reply["result"]
    finally:
        result.unlink(missing_ok=True)
