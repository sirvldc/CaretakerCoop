"""EOS 1.20.1.3 x64 binding. Only use the mod's own public game client.
No developer login, account password or privileged server credential belongs here.
Run once per process. All SDK calls and callbacks run on one thread.
"""

import ctypes as c
import json, hashlib, re, time, sys
from pathlib import Path
from epic_pipe import socket_name

SDK_SHA256 = "8388bf14d862eac527263d76a5fb144062622b3c38b6043286ccb7767ed6aaf9"
DLL = "EOSSDK-Win64-Shipping.dll"
WINDOWS_RUNTIME = {
    "license.txt": "775719b33434ee0a1fecb70a44feb477ca9d8f9dc8d9877e4ba73af1f2332afe",
    "ThirdPartySoftwareNotice.txt": "9aa38890a43af9304c06ac03f8ba6288bba7373ad73474633b6200caf3198c32",
    DLL: SDK_SHA256,
}
WINDOWS_SOURCE = "EOS-Contrib/eos_plugin_for_unity/5079d0ff3c5dafc463f53272f93504e054089702/Assets/Plugins/Windows/x64/"


def install_runtime(folder):
    """Fetch only the published x64 files, verify every digest before installation."""
    import tempfile, urllib.request

    folder.mkdir(parents=True, exist_ok=True)
    if folder.resolve() != folder.absolute():
        raise ValueError("Unexpected redirected Epic folder.")
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        staged = []
        for name, expected in WINDOWS_RUNTIME.items():
            path = folder / name
            if path.exists():
                if (
                    path.is_symlink()
                    or hashlib.sha256(path.read_bytes()).hexdigest() != expected
                ):
                    raise ValueError(
                        "Different Epic runtime found. Existing files left untouched."
                    )
                continue
            prefix = (
                "https://media.githubusercontent.com/media/"
                if name == DLL
                else "https://raw.githubusercontent.com/"
            )
            with urllib.request.urlopen(
                prefix + WINDOWS_SOURCE + name, timeout=45
            ) as src:
                data = src.read(24 * 1024 * 1024)
            if hashlib.sha256(data).hexdigest() != expected:
                raise ValueError(f"Epic download verification failed for {name}.")
            stage = Path(temp) / name
            stage.write_bytes(data)
            staged.append((stage, path))
        for stage, path in staged:
            stage.rename(path)


if sys.platform == "linux":
    DLL = "libEOSSDK-Linux-Shipping.so"
    SDK_SHA256 = "7e499189a490e7ed39f13cd752a95642ea7ef56da037d326e12eb26d39ac20ae"
P, I, S, B, U, Q = c.c_void_p, c.c_int32, c.c_char_p, c.c_uint8, c.c_uint32, c.c_uint64
ref = c.byref


def record(name, fields):
    return type(name, (c.Structure,), {"_fields_": fields})


Init = record(
    "Init",
    [
        ("api", I),
        ("alloc", P),
        ("realloc", P),
        ("free", P),
        ("name", S),
        ("version", S),
        ("reserved", P),
        ("sys", P),
        ("affinity", P),
    ],
)
Client = record("Client", [("id", S), ("secret", S)])
Platform = record(
    "Platform",
    [
        ("api", I),
        ("reserved", P),
        ("product", S),
        ("sandbox", S),
        ("client", Client),
        ("server", I),
        ("encryption", S),
        ("country", S),
        ("locale", S),
        ("deployment", S),
        ("flags", Q),
        ("cache", S),
        ("budget", U),
        ("rtc", P),
        ("integrated", P),
        ("system", P),
        ("timeout", P),
    ],
)
Device = record("Device", [("api", I), ("model", S)])
Credentials = record("Credentials", [("api", I), ("token", S), ("type", I)])
User = record("User", [("api", I), ("name", S), ("nsa", S)])
Login = record(
    "Login", [("api", I), ("creds", c.POINTER(Credentials)), ("user", c.POINTER(User))]
)
Create = record("Create", [("api", I), ("token", P)])
Result = record("Result", [("code", I), ("data", P)])
Created = record("Created", Result._fields_ + [("local", P)])
Logged = record("Logged", Created._fields_ + [("continuation", P)])
Sock = record("Sock", [("api", I), ("name", c.c_char * 33)])
Notify = record("Notify", [("api", I), ("local", P), ("socket", c.POINTER(Sock))])
Request = record(
    "Request", [("data", P), ("local", P), ("remote", P), ("socket", c.POINTER(Sock))]
)
Established = record(
    "Established", Request._fields_ + [("connection", I), ("network", I)]
)
Accept = record(
    "Accept", [("api", I), ("local", P), ("remote", P), ("socket", c.POINTER(Sock))]
)
Relay = record("Relay", [("api", I), ("mode", I)])
Send = record(
    "Send",
    Accept._fields_
    + [
        ("channel", B),
        ("length", U),
        ("buf", P),
        ("delay", I),
        ("reliability", I),
        ("noauto", I),
    ],
)
Receive = record("Receive", [("api", I), ("local", P), ("length", U), ("channel", P)])


FIELDS = ("product", "sandbox", "deployment", "client_id", "client_secret")
Blob = record("Blob", [("length", U), ("data", P)])


def protect(data, decode=False):
    """Windows DPAPI, current user scope. The secret never goes into a command argument."""
    buffer = c.create_string_buffer(data)
    src = Blob(len(data), c.cast(buffer, P))
    out = Blob()
    crypt = c.WinDLL("crypt32", use_last_error=True)
    call = crypt.CryptUnprotectData if decode else crypt.CryptProtectData
    call.argtypes = [P, P, P, P, P, U, P]
    call.restype = I
    if not call(ref(src), None, None, None, None, 1, ref(out)):
        raise c.WinError(c.get_last_error())
    try:
        return c.string_at(out.data, out.length)
    finally:
        free = c.windll.kernel32.LocalFree
        free.argtypes = [P]
        free.restype = P
        free(out.data)


def save_settings(folder, data):
    validate(data)
    encrypted = protect(json.dumps(data).encode("utf-8"))
    folder.mkdir(parents=True, exist_ok=True)
    temp = folder / "client.tmp"
    temp.write_bytes(encrypted)
    temp.replace(folder / "client.dat")


def bundled():
    base = Path(getattr(sys, "_MEIPASS", Path(__file__).parent))
    if getattr(sys, "frozen", False) and not (base / "player.cfg").is_file():
        base = Path(sys.executable).parent
    return base / "player.cfg"


def settings(path):
    if bundled().is_file():
        return validate(json.loads(bundled().read_bytes()))
    if not path.is_file():
        raise ValueError(
            "Epic client settings missing. Set up CaretakerCoop in the Epic Developer Portal first."
        )
    return validate(json.loads(protect(path.read_bytes(), True)))


def validate(data):
    names = FIELDS
    if not isinstance(data, dict) or set(data) != set(names):
        raise ValueError("Expected the five EOS game client fields.")
    values = []
    for field in names:
        value = data[field]
        if not isinstance(value, str) or not re.fullmatch(
            r"[A-Za-z0-9._~+/=-]{10,64}", value
        ):
            raise ValueError(f"Check the EOS {field} field.")
        values.append(value.encode())
    return values


def checked(code, name):
    if code:
        raise RuntimeError(f"Epic {name} failed ({code})")


def bind(dll):
    dll = Path(dll).resolve(strict=True)
    with dll.open("rb") as f:
        if (
            hashlib.file_digest(f, "sha256").hexdigest() != SDK_SHA256
            or c.sizeof(P) != 8
        ):
            raise RuntimeError("Expected the pinned Epic SDK for this x64 platform.")
    lib = c.CDLL(str(dll)) if sys.platform == "linux" else c.WinDLL(str(dll))

    def api(name, ret, *args):
        f = getattr(lib, "EOS_" + name)
        f.argtypes, f.restype = args, ret
        setattr(lib, name, f)

    api("GetVersion", S)
    if not lib.GetVersion().startswith(b"1.20.1.3-"):
        raise ValueError("SDK version mismatch")
    api("Initialize", I, P)
    api("Shutdown", I)
    api("Platform_Create", P, P)
    api("Platform_Tick", None, P)
    api("Platform_Release", None, P)
    api("Platform_GetConnectInterface", P, P)
    api("Platform_GetP2PInterface", P, P)
    api("ProductUserId_FromString", P, S)
    api("ProductUserId_ToString", I, P, P, P)
    for name in ("CreateDeviceId", "Login", "CreateUser"):
        api("Connect_" + name, None, P, P, P, P)
    for name in (
        "Connect_AddNotifyAuthExpiration",
        "P2P_AddNotifyPeerConnectionRequest",
        "P2P_AddNotifyPeerConnectionEstablished",
    ):
        api(name, Q, P, P, P, P)
        api(name.replace("AddNotify", "RemoveNotify"), None, P, Q)
    for name in (
        "SetRelayControl",
        "SendPacket",
        "AcceptConnection",
        "CloseConnections",
    ):
        api("P2P_" + name, I, P, P)
    api("P2P_ReceivePacket", I, P, P, P, P, P, P, P)
    return lib


class Radio:
    def __init__(self, directory):
        self.sdk = bind(Path(directory) / DLL)
        self.initialized = False
        self.platform = self.notifications = self.expire = None
        self.established = None
        self.relay_peers = set()
        self.direct_peers = set()
        self.allow_direct = False
        self.entry = self.entry_notify = self.rooms = None
        self.callbacks = []
        self.remote_ids = {}
        self.renew = False
        self.err = None
        self.paths = Path(directory)

    def initialize(self):
        checked(
            self.sdk.Initialize(
                ref(Init(5, None, None, None, b"CaretakerCoop", b"0.4.15"))
            ),
            "initialize",
        )
        self.initialized = True

    def callback(self, kind, fn):
        cb = c.CFUNCTYPE(None, c.POINTER(kind))(fn)
        self.callbacks.append(cb)
        return cb

    def wait(self, method, options, result):
        replies = []

        def done(ptr):
            replies.append(result.from_buffer_copy(ptr.contents))

        cb = self.callback(result, done)
        getattr(self.sdk, "Connect_" + method)(self.connect, ref(options), None, cb)
        deadline = time.monotonic() + 35
        while not replies:
            if time.monotonic() > deadline:
                raise TimeoutError(f"Epic {method} timed out")
            self.sdk.Platform_Tick(self.platform)
            time.sleep(0.007)
        return replies[0]

    def login(self, allow_creation):
        creds = Credentials(1, None, 10)
        person = User(2, b"Caretaker", None)
        reply = self.wait(
            "Login", Login(2, c.pointer(creds), c.pointer(person)), Logged
        )
        if reply.code == 3 and reply.continuation and allow_creation:
            reply = self.wait("CreateUser", Create(1, reply.continuation), Created)
        checked(reply.code, "Connect login")
        if not reply.local:
            raise RuntimeError("Missing product user")
        return reply.local

    def start(self, key, remote=None, *, client=None):
        if client is None:
            client = settings(self.paths / "client.dat")
        product, sandbox, deployment, client_id, secret = client
        self.initialize()
        self.options = Platform(
            15,
            None,
            product,
            sandbox,
            Client(client_id, secret),
            0,
            None,
            None,
            None,
            deployment,
            2,
            None,
            4,
        )
        self.platform = self.sdk.Platform_Create(ref(self.options))
        if not self.platform:
            raise RuntimeError("Epic platform initialization failed")
        self.connect = self.sdk.Platform_GetConnectInterface(self.platform)
        self.p2p = self.sdk.Platform_GetP2PInterface(self.platform)
        if not self.connect or not self.p2p:
            raise RuntimeError("Epic interfaces unavailable")
        checked(
            self.sdk.P2P_SetRelayControl(self.p2p, ref(Relay(1, 1 if self.allow_direct else 2))), "set relay policy"
        )
        model = b"Linux PC" if sys.platform == "linux" else b"Windows PC"
        result = self.wait("CreateDeviceId", Device(1, model), Result)
        if result.code != 24:
            checked(result.code, "Connect device registration")
        self.local = self.login(True)
        self.identity = self.name(self.local)
        if remote == self.identity:
            raise ValueError("Host and guest need separate Epic product users.")
        self.socket = Sock(1, socket_name(key).encode())
        self.allowed = remote

        def renewed(_):
            self.renew = True

        def established(ptr):
            try:
                event = ptr.contents
                peer = self.name(event.remote)
                if event.network == 1 and self.allow_direct:
                    self.direct_peers.add(peer)
                    self.relay_peers.discard(peer)
                elif event.network == 2:
                    self.relay_peers.add(peer)
                    self.direct_peers.discard(peer)
                else:
                    raise RuntimeError("Epic connection did not match the selected route policy")
            except Exception as exc:
                self.err = exc

        def incoming(ptr):
            try:
                request = ptr.contents
                if request.local != self.local or not request.socket:
                    return
                name = request.socket.contents.name
                if name != self.socket.name and (
                    not self.entry or name != self.entry.name
                ):
                    return
                if self.allowed and self.name(request.remote) != self.allowed:
                    return
                opts = Accept(1, self.local, request.remote, request.socket)
                checked(
                    self.sdk.P2P_AcceptConnection(self.p2p, ref(opts)), "accept peer"
                )
            except Exception as exc:
                self.err = exc

        self.expire = self.sdk.Connect_AddNotifyAuthExpiration(
            self.connect, ref(I(1)), None, self.callback(I, renewed)
        )
        opts = Notify(1, self.local, c.pointer(self.socket))
        self.incoming = self.callback(Request, incoming)
        self.notifications = self.sdk.P2P_AddNotifyPeerConnectionRequest(
            self.p2p, ref(opts), None, self.incoming
        )
        self.established = self.sdk.P2P_AddNotifyPeerConnectionEstablished(
            self.p2p, ref(opts), None, self.callback(Established, established)
        )
        if not self.expire or not self.notifications or not self.established:
            raise RuntimeError("Epic notification setup failed")
        self.buffer = c.create_string_buffer(1170)
        self.recvopts = Receive(2, self.local, 1170, None)
        return self.identity

    def name(self, user):
        buf = c.create_string_buffer(33)
        length = I(33)
        checked(self.sdk.ProductUserId_ToString(user, buf, ref(length)), "product user")
        return buf.value.decode("ascii")

    def tick(self):
        self.sdk.Platform_Tick(self.platform)
        if self.err:
            raise self.err
        if self.renew:
            self.renew = False
            if self.login(False) != self.local:
                raise RuntimeError("Epic identity changed")

    def publish(self, title, world, key, channel):
        import epic_rooms

        self.rooms = epic_rooms.Directory(self)
        room = self.rooms.advertise(title)
        self.seats = epic_rooms.Seats(world, key, channel)
        self.entry = Sock(1, socket_name(epic_rooms.entry_key(room)).encode())
        opts = Notify(1, self.local, c.pointer(self.entry))
        self.entry_notify = self.sdk.P2P_AddNotifyPeerConnectionRequest(
            self.p2p, ref(opts), None, self.incoming
        )
        if not self.entry_notify:
            raise RuntimeError("Lobby connection setup failed")
        return room

    def send(self, peer, data, entry=False):
        if not 0 < len(data) <= 1170:
            raise ValueError("Invalid Epic packet length")
        if peer not in self.remote_ids:
            uid = self.sdk.ProductUserId_FromString(peer.encode("ascii"))
            if not uid:
                raise ValueError("Invalid Epic product user")
            self.remote_ids[peer] = uid
        buf = c.create_string_buffer(data)
        opts = Send(
            3,
            self.local,
            self.remote_ids[peer],
            c.pointer(self.entry if entry else self.socket),
            0,
            len(data),
            c.cast(buf, P),
            1,
            2,
            0,
        )
        result = self.sdk.P2P_SendPacket(self.p2p, ref(opts))
        if result == 22:
            return False
        checked(result, "send")
        return True

    def recv(self):
        peer, sock, channel, n = P(), Sock(), B(), U()
        code = self.sdk.P2P_ReceivePacket(
            self.p2p,
            ref(self.recvopts),
            ref(peer),
            ref(sock),
            ref(channel),
            self.buffer,
            ref(n),
        )
        if code == 18:
            return None
        checked(code, "receive")
        if self.entry and sock.name == self.entry.name and channel.value == 0:
            uid = self.name(peer)
            answer = self.seats.answer(uid, self.buffer.raw[: n.value])
            if answer:
                self.send(uid, answer, entry=True)
            return None
        if sock.name != self.socket.name or channel.value != 0:
            return None
        return self.name(peer), self.buffer.raw[: n.value]

    def close(self):
        if self.entry_notify:
            self.sdk.P2P_RemoveNotifyPeerConnectionRequest(self.p2p, self.entry_notify)
            self.sdk.P2P_CloseConnections(
                self.p2p, ref(Notify(1, self.local, c.pointer(self.entry)))
            )
        if self.rooms:
            try:
                self.rooms.close()
            except (RuntimeError, TimeoutError):
                pass
        if self.established:
            self.sdk.P2P_RemoveNotifyPeerConnectionEstablished(
                self.p2p, self.established
            )
        if self.notifications:
            self.sdk.P2P_RemoveNotifyPeerConnectionRequest(self.p2p, self.notifications)
            self.sdk.P2P_CloseConnections(
                self.p2p, ref(Notify(1, self.local, c.pointer(self.socket)))
            )
            # Deliver the transport close before releasing the platform. A
            # successor probe and the real guest reuse the same device user.
            until = time.monotonic() + 0.65
            while time.monotonic() < until:
                self.sdk.Platform_Tick(self.platform)
                time.sleep(0.005)
        if self.expire:
            self.sdk.Connect_RemoveNotifyAuthExpiration(self.connect, self.expire)
        if self.platform:
            self.sdk.Platform_Release(self.platform)
        if self.initialized:
            self.sdk.Shutdown()
