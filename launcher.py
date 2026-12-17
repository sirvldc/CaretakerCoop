"""Windows launcher and additive installer for the Steam release."""

from pathlib import Path
import socket
import epic_pipe, epic_session, epic_rooms, epic_sdk
import updates
import hashlib, hmac, ipaddress, os, re, secrets, shutil, subprocess, sys, tempfile, time, urllib.request, zipfile
import tkinter as tk
from tkinter import ttk, filedialog

ROOT = (
    Path(sys.executable if getattr(sys, "frozen", False) else __file__).resolve().parent
)
if getattr(sys, "frozen", False) and (Path(sys._MEIPASS) / "ue.zip").is_file():
    ROOT = Path(sys._MEIPASS)
BRIDGE = ROOT / "caretaker-coop.exe"
if not BRIDGE.exists():
    BRIDGE = ROOT / "target/release/caretaker-coop.exe"
DATA = Path(os.environ["USERPROFILE"]) / "AppData/Local"
PROFILES = DATA / "CaretakerCoop"
SINGLE = DATA / "Voyage/Saved"
VERSION = "27024100"
URL = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/zDEV-UE4SS_v4.0.0.zip"
ZIP_HASH = "02401c207b8fecfa0f38e8bf4df1d83ee87d7e190af2f02ca5d4bc7cd7c2ef8c"
PROXY = "21fafb3e49958e2b16721d57d5c1af3efcaaaE6d91a430bb6124a67e80f5fb42".lower()
ENGINE = "3843d81a8280096b0de3c750eebf15507e374c250dc551cbf07e7be7acc1e2ba"
FLAGS = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def digest(p):
    with p.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def lan_addresses():
    try:
        candidates = {
            ipaddress.IPv4Address(ip)
            for ip in socket.gethostbyname_ex(socket.gethostname())[2]
        }
    except OSError:
        return []
    local = [
        ip
        for ip in candidates
        if ip.is_private
        and not (ip.is_link_local or ip.is_loopback or ip.is_unspecified)
    ]
    return [str(ip) for ip in sorted(local)]


def invitation(value, fallback):
    endpoint, sep, code = value.strip().rpartition("/")
    if not re.fullmatch("[a-f0-9]{16}-[a-f0-9]{64}", code):
        raise ValueError("Paste the complete invitation.")
    addr = ipaddress.IPv4Address(endpoint if sep else fallback.strip())
    if addr.is_multicast or int(addr) == 0xFFFFFFFF:
        raise ValueError("Enter the host’s LAN IPv4 address.")
    return addr, code


def detect():
    import winreg

    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam") as k:
        root = Path(winreg.QueryValueEx(k, "SteamPath")[0])
    config = (root / "steamapps/libraryfolders.vdf").read_text(encoding="utf-8")
    for library in [root] + [
        Path(p.replace("\\\\", "\\")) for p in re.findall(r'"path"\s+"([^"]+)"', config)
    ]:
        manifest = library / "steamapps/appmanifest_1783560.acf"
        if not manifest.exists():
            continue
        text = manifest.read_text(encoding="utf-8")
        if not re.search(r'"buildid"\s+"' + VERSION + r'"', text):
            raise ValueError("This Steam build needs a new compatibility check.")
        folder = re.search(r'"installdir"\s+"([^"]+)"', text)[1]
        binary = manifest.parent / "common" / folder / "Voyage/Binaries/Win64"
        if (binary / "VoyageSteam-Win64-Shipping.exe").is_file():
            return root / "steam.exe", binary
    raise FileNotFoundError("Steam cannot find The Last Caretaker.")


def running():
    r = subprocess.check_output(
        [
            "tasklist",
            "/FI",
            "IMAGENAME eq VoyageSteam-Win64-Shipping.exe",
            "/FO",
            "CSV",
            "/NH",
        ],
        creationflags=FLAGS,
    )
    return b"VoyageSteam-Win64-Shipping.exe" in r


def copy_verified(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    with src.open("rb") as f, dst.open("xb") as g:
        shutil.copyfileobj(f, g)
    if digest(src) != digest(dst):
        raise ValueError(f"Backup mismatch for {src.name}")


def backup(binary):
    dest = (
        PROFILES
        / "Backups"
        / (time.strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(3))
    )
    for src in [
        binary,
        SINGLE / "SaveGames",
        SINGLE / "SaveGameBackups",
        SINGLE / "Config",
    ]:
        if not src.exists():
            continue
        for file in src.rglob("*"):
            if (
                file.is_file()
                and not file.is_symlink()
                and "ue4ss" not in file.relative_to(src).parts
            ):
                copy_verified(file, dest / src.name / file.relative_to(src))
    return dest


def package():
    for path in [ROOT / "ue.zip", ROOT / ".local/ue.zip"]:
        if path.is_file() and digest(path) == ZIP_HASH:
            return path
    PROFILES.mkdir(exist_ok=True, parents=True)
    path = PROFILES / "UE4SS-4-dev.zip"
    if not path.exists() or digest(path) != ZIP_HASH:
        part = path.with_suffix(".partial")
        with urllib.request.urlopen(URL, timeout=45) as src, part.open("wb") as dst:
            shutil.copyfileobj(src, dst)
        if digest(part) != ZIP_HASH:
            raise ValueError("UE4SS download failed SHA-256 verification")
        part.replace(path)
    return path


def installed(binary):
    ue = binary / "ue4ss"
    proxy = binary / "dwmapi.dll"
    if not ue.exists() and not proxy.exists():
        return False
    if not (
        proxy.is_file()
        and digest(proxy) == PROXY
        and (ue / "UE4SS.dll").exists()
        and digest(ue / "UE4SS.dll") == ENGINE
        and (ue / "Mods/mods.txt").read_text().strip() == "CaretakerCoop : 1"
        and (ue / "Mods/CaretakerCoop/Scripts/main.lua").exists()
    ):
        raise RuntimeError(
            "Another or incomplete UE4SS installation exists. Left untouched."
        )
    return True


def move_loader(src, dst):
    """Wait briefly for transient Windows locks while moving loader files."""
    for delay in (0.05, 0.1, 0.2, 0.3, 0.4, None):
        try:
            return src.rename(dst)
        except PermissionError as exc:
            if (
                delay is None
                or getattr(exc, "winerror", None) not in (5, 32, 33)
                or dst.exists()
            ):
                raise
            time.sleep(delay)


UPGRADES = {
    "props.lua": {
        "68c86c0163f6a59e3afcd8ea0c245ac1ea4e96c834b3c77bd9148ab5a6e88c35",
    },
    "power.lua": {
        "f3433b852946c8e7695717b56cdc11c288e66fbf13bb5dbbbb653122a78edc97",
    },
    "main.lua": {
        "1dca786c3d6325274e15a6bae3f07b20777e3bc8483d6782175fb38015a8cd8b",
    },
    "boat.lua": {
        "728c7bd8c7a5f16bd9b2a975778e062ef1c2f8a8f15d7c4fd79bf51dfe3d1eb2",
        "dd86ab69e7af2d64539e856cf33561c1d3063281a09fc324d6cd16e14400217e",
    },
    "boxes.lua": {
        "ac4e7ebff3dc1d1ca185adcf7424123ea9d49ca7342927dd42441017f308fee0",
        "a619b8dcee303059d808816d71099d3e00a40941d39c182b07b0a9382bd5391c",
    },
    "bridge.lua": {
        "f5d62194eb9ea7fba735150afa0780cbd347d8433bc66eeb34dc16cd7bb7e045",
        "a0a2b19b5120b75221ace26c2fdc0d3ee2e03c266dfb70c2bf835d50ac545085",
    },
    "build.lua": {
        "9c06528d55180158794d7c939e30109da271c3099367ef6f275f2a254a6b7adc",
    },
    "crew.lua": {
        "d0f6d87d8e1d6726e6d8d04c08e13543ce0cb205ee2f951e796d873b4a8e13f8",
        "14a3e9115636de45b8242d4d1711e19d4dd731baf436b35a5abec7b4dec86905",
    },
    "peerinv.lua": {
        "14cc3a8a95fcce1c043e8decb51515bf518b4014534c03868c3b07646493037d",
    },
    "quests.lua": {
        "2d51e9e47323d3781e95bff5fb198c4c57ef4cc804bdb6349b31c9a458347f78",
        "1a8987567f272d4d4171ffcc01bd3bd9b7681ece225ed2fbb5b7fa4c6af7e109",
    },
    "session.lua": {
        "9f837770f1cd4a6fdc3aed4ae86c372c044ae2cce61fe1723602cb08800c461c",
        "18da5181cf12cde22be039d8c11966bb017106d60440afdae5adb14e8fa43454",
        "772bfe4da3bffe94425a268530e12b67d87254891051639261c7e44be764a535",
    },
}


def install(binary):
    if not (ROOT / "mod/Scripts/main.lua").is_file():
        raise RuntimeError(
            "Extract the entire CaretakerCoop folder before running the launcher."
        )
    if installed(binary):
        scripts = binary / "ue4ss/Mods/CaretakerCoop/Scripts"
        changed = [
            p
            for p in (ROOT / "mod/Scripts").glob("*.lua")
            if not (scripts / p.name).is_file() or digest(p) != digest(scripts / p.name)
        ]
        if not changed:
            return
        for src in changed:
            old = scripts / src.name
            if src.name in {"gear.lua","hud.lua"} and not old.exists() and old.resolve()==old.absolute():
                continue
            if (
                not old.is_file()
                or old.resolve() != old.absolute()
                or digest(old) not in UPGRADES.get(src.name, set())
            ):
                raise RuntimeError(
                    "Different scripts detected. Use Remove loader first. Existing files are archived."
                )
        vault = PROFILES / "Backups" / ("upgrade-" + secrets.token_hex(6))
        for src in changed:
            if (scripts / src.name).exists():
                copy_verified(scripts / src.name, vault / src.name)
        for src in changed:
            safe_copy(src, scripts / src.name)
        return
    archive = package()
    backup(binary)
    with tempfile.TemporaryDirectory(dir=binary) as tmp:
        stage = Path(tmp)
        with zipfile.ZipFile(archive) as z:
            z.extractall(stage)
        ue = stage / "ue4ss"
        ini = ue / "UE4SS-settings.ini"
        ini.write_text(
            re.sub(
                r"(?m)^((?:Gui)?Console(?:Enabled|Visible)) = 1",
                r"\1 = 0",
                ini.read_text(),
            )
        )
        (ue / "Mods/mods.txt").write_text("CaretakerCoop : 1\n")
        shutil.copytree(ROOT / "mod", ue / "Mods/CaretakerCoop")
        move_loader(ue, binary / "ue4ss")
        try:
            move_loader(stage / "dwmapi.dll", binary / "dwmapi.dll")
        except Exception:
            move_loader(binary / "ue4ss", ue)
            raise


def remove(binary):
    if not installed(binary):
        return
    ue = binary / "ue4ss"
    archive = binary.parent / ("CaretakerCoop-archive-" + secrets.token_hex(5))
    archive.mkdir()
    proxy = binary / "dwmapi.dll"
    move_loader(proxy, archive / proxy.name)
    try:
        move_loader(ue, archive / ue.name)
    except Exception:
        move_loader(archive / proxy.name, proxy)
        raise
    return archive


def check_save(path):
    if (
        path.name.lower().startswith("account")
        or path.suffix.lower() != ".sav"
        or not 64 <= path.stat().st_size <= 32 * 1024**2
    ):
        raise ValueError("Select a Voyage world save up to 32 MiB.")
    with path.open("rb") as f:
        if f.read(4) != b"\xc1\x83\x2a\x9e":
            raise ValueError("Unexpected Voyage save header.")


def profile_name(world, slot):
    if not re.fullmatch("[a-f0-9]{16}", world) or slot not in range(1, 5):
        raise ValueError("Invalid world or seat")
    return f"crew_{world}_{slot}"


def safe_copy(src, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and digest(src) == digest(dest):
        return
    temp = dest.parent / (secrets.token_hex(8) + ".tmp")
    copy_verified(src, temp)
    temp.replace(dest)


def persist(folder, channel):
    """Keep local inventories and the received checkpoint through loader upgrades."""
    for pattern in ("inv_*.txt", "spelare_*.txt", "migration.sav"):
        for src in channel.glob(pattern):
            if (
                src.is_file()
                and src.stat().st_size
                and time.time() - src.stat().st_mtime > 0.25
            ):
                safe_copy(src, folder / "Crew" / src.name)


def latest(pattern):
    return max(PROFILES.glob(pattern), key=lambda p: p.stat().st_mtime, default=None)


def crew_rows(channel, me, nickname, now=None):
    """Report gameplay RTT including both mailboxes, separately from transport presence."""
    now = time.time() if now is None else now

    def recent(name):
        try:
            path=channel/name
            if now-path.stat().st_mtime < 5:
                return path.read_text(encoding="ascii")[:1024]
        except (OSError, UnicodeError):
            pass
        return ""

    links=recent("network.status").strip().split(",")
    records={}
    for line in recent("crew.status").splitlines():
        match=re.fullmatch(r"([1-4])\|([a-zA-Z0-9_ -]{1,16})\|(-?\d{1,6})\|(-?\d{1,6})\|(\d{1,4})\|(\d{1,7})", line)
        if match:
            seat,name,rtt,jitter,hz,age=match.groups()
            records[int(seat)]=(name,int(rtt),int(jitter),int(hz),int(age))
    rows=[]
    for i in range(1,5):
        role="Host" if i==1 else "Guest"
        if i==me:
            rows.append((nickname or "Caretaker "+str(i), role+"   /   You", "Local"))
        elif i in records:
            name,rtt,jitter,hz,age=records[i]
            metrics=f"{rtt} ms ping   /   {jitter} ms jitter" if rtt>=0 and jitter>=0 else "Measuring ping..."
            state=f"{age/1000:.1f}s since update" if age>=2000 else f"{hz} updates/s"
            rows.append((name,role+"   /   "+state,metrics if age<2000 else "Waiting for movement"))
        elif str(i) in links:
            rows.append(("Caretaker "+str(i),role+"   /   Linked","Waiting for world"))
        else:
            rows.append(("Open seat",role,""))
    return rows


def status_text(slot, channel, folder):
    def read(name):
        path = channel / name
        if path.is_file() and time.time() - path.stat().st_mtime < 10:
            return path.read_text().strip()
        return ""

    links = read("network.status")
    standby = read("standby")
    if slot != 1 and "1" not in links:
        return "Reconnecting to host. Pause play until the connection returns."
    game = read("game.status")
    if not game:
        return "Connected. Waiting for Voyage to enter the world. Check the Mods detected prompt."
    actors, _, problem = game.partition("|")
    seats = sorted([str(slot)] + ([n for n in actors.split(",") if n]))
    save = (
        folder / "Saved/SaveGames/CC_Checkpoint.sav"
        if slot == 1
        else channel / "migration.sav"
    )
    checkpoint = (
        time.strftime("%H:%M:%S", time.localtime(save.stat().st_mtime))
        if save.exists()
        else "pending"
    )
    return f"In world • seats {', '.join(seats)} • checkpoint {checkpoint}\n" + (
        f"See UE4SS.log for {problem}"
        if problem
        else (
            "F8 saves a checkpoint."
            + (f" Backup host is seat {standby}." if standby else "")
            if slot == 1
            else "Stay connected for the next checkpoint."
        )
    )


def prepare(binary, slot, world, source=None):
    name = profile_name(world, slot)
    folder = PROFILES / name
    saves = folder / "Saved/SaveGames"
    channel = binary / "ue4ss/Mods/CaretakerCoop/io" / name
    for dest, root in ((saves, DATA), (channel, binary)):
        if dest.resolve() != root.resolve() / dest.relative_to(root):
            raise ValueError("Unexpected redirected profile path")
    channel.mkdir(parents=True, exist_ok=True)
    saves.mkdir(parents=True, exist_ok=True)
    for p in (folder, saves, channel):
        if not p.resolve().is_relative_to(
            (PROFILES if p != channel else binary).resolve()
        ):
            raise ValueError("Unexpected profile path")
    vault = (
        folder
        / "History"
        / (time.strftime("%Y%m%d-%H%M%S") + "-" + secrets.token_hex(2))
    )
    for file in [
        *saves.glob("CC_*.sav"),
        *channel.glob("*.txt"),
        channel / "migration.sav",
    ]:
        if file.is_file():
            copy_verified(file, vault / file.name)
    for n in [
        "in.msg",
        "out.msg",
        "ready",
        "stop",
        "in.part",
        "out.tmp",
        "network.status",
        "game.status",
        "crew.status",
        "nickname.txt",
        "handover.txt",
        "transition",
        "restart",
        "standby",
        "retired",
        "epic.user",
        "epic.error",
        "epic.alive",
    ]:
        (channel / n).unlink(missing_ok=True)
    for stored in (folder / "Crew").glob("*.txt"):
        if not (channel / stored.name).exists():
            copy_verified(stored, channel / stored.name)
    if slot == 1:
        check_save(source)
        target = saves / "CC_World.sav"
        if source.resolve() != target.resolve():
            tmp = saves / (secrets.token_hex(6) + ".tmp")
            copy_verified(source, tmp)
            tmp.replace(target)
        stale = saves / "CC_Checkpoint.sav"
        if stale.exists():
            stale.rename(vault / "previous.sav")
        if source.name == "migration.sav":
            # A promoted guest keeps its own backpack, never the old host's gear.
            origin = source.parent
            previous = origin.parent.name if origin.name == "Crew" else origin.name
            inv = origin / ("inv_" + previous + ".txt")
            handover = channel / "handover.txt"
            if inv.is_file():
                copy_verified(inv, handover)
            else:
                handover.touch()
    else:
        inv = channel / ("inv_" + name + ".txt")
        if not inv.exists():
            members = list(PROFILES.glob(f"crew_{world}_*/Crew/inv_*.txt")) + list(
                PROFILES.glob(f"crew_{world}_1/Crew/spelare_*.txt")
            )
            if members:
                copy_verified(max(members, key=lambda p: p.stat().st_mtime), inv)
    return folder, channel


def launch(steam, folder, slot):
    role = "host" if slot == 1 else "guest"
    subprocess.Popen(
        [
            steam,
            "-applaunch",
            "1783560",
            "-UserDir=" + str(folder),
            "-ccProfile=" + folder.name,
            "-ccRole=" + role,
        ],
        creationflags=FLAGS,
    )


def transition(channel, slot, world, key, online=False):
    path = channel / "transition"
    if slot == 1 or not path.is_file():
        return None
    action, ip, generation, checksum, planned = path.read_text().split()
    if (
        action not in ("follow", "promote")
        or planned not in ("0", "1")
        or not re.fullmatch("[a-f0-9]{16}", generation)
    ):
        raise ValueError("Invalid host migration plan")
    if online:
        if not re.fullmatch("eos-[0-9a-f]{32}", ip) or int(ip[4:], 16) == 0:
            raise ValueError("Invalid Epic successor")
        addr = ip[4:]
        if (addr == (channel / "epic.user").read_text()) != (action == "promote"):
            raise ValueError("Epic successor identity mismatch")
    else:
        addr = ipaddress.IPv4Address(ip)
        if addr.is_unspecified or addr.is_multicast:
            raise ValueError("Unusable migration address")
    source = channel / "migration.sav"
    check_save(source)
    if not hmac.compare_digest(checksum, digest(source)):
        raise ValueError(
            "Checkpoint changed during migration. Use Take over to recover."
        )
    token = hmac.digest(
        bytes.fromhex(key),
        ("CaretakerCoop/3/" + world + "/" + generation).encode(),
        "sha256",
    ).hex()
    return action, str(addr), token, source, planned == "1"


def bridge_command(slot, address, channel, folder):
    return [BRIDGE, str(slot), str(address) + ":47836", channel, folder]


def start_bridge(slot, address, channel, folder, key, auto=True):
    with (folder / "bridge.log").open("ab") as stream:
        return subprocess.Popen(
            bridge_command(slot, address, channel, folder),
            env={
                **os.environ,
                "CC_KEY": key,
                "CC_MIGRATION": str(int(auto)),
                "CC_PROBE": "0",
            },
            stdout=stream,
            stderr=stream,
            creationflags=FLAGS,
        )


class Launcher:
    online = False

    def __init__(self, root):
        self.root = root
        self.proc = None
        self.live = False
        self.world = secrets.token_hex(8)
        self.source = None
        root.title("CaretakerCoop  /  Multiplayer")
        root.resizable(False, False)
        bg = "#0b1c25"
        root.configure(bg=bg, padx=28, pady=24)
        self.mode = tk.StringVar(value="Host")
        self.slot = tk.StringVar(value="2")
        self.addr = tk.StringVar(value="0.0.0.0")
        self.code = tk.StringVar()
        self.status = tk.StringVar(
            value="Choose a world copy and share the invitation privately."
        )
        self.file = tk.StringVar(value="No world selected")

        def label(text, row, **kw):
            tk.Label(
                root,
                text=text,
                bg=bg,
                fg=kw.pop("fg", "#acd0d6"),
                font=kw.pop("font", ("Segoe UI", 10)),
                anchor="w",
                justify="left",
                **kw,
            ).grid(row=row, column=0, columnspan=3, sticky="ew", pady=4)

        label("CARETAKER  /  CO-OP", 0, font=("Segoe UI", 21, "bold"), fg="#ffca78")
        label(
            "v"
            + updates.VERSION
            + "    •    Online and LAN    •    Steam build "
            + VERSION,
            1,
        )
        tabs = tk.Frame(root, bg=bg)
        tabs.grid(row=2, column=0, columnspan=3, sticky="ew", pady=14)
        for option in ("Host", "Join", "Take over"):
            ttk.Radiobutton(
                tabs, text=option, variable=self.mode, value=option, command=self.change
            ).pack(side="left", padx=(0, 14))
        public = epic_sdk.bundled().is_file()
        self.epic_var = tk.BooleanVar(
            value=public or (PROFILES / "Epic/client.dat").is_file()
        )
        self.epic_toggle = ttk.Checkbutton(
            tabs, text="Online", variable=self.epic_var, command=self.change
        )
        self.epic_toggle.pack(side="left")
        self.listed = tk.BooleanVar(value=public)
        self.list_toggle = ttk.Checkbutton(
            tabs, text="Public", variable=self.listed, command=self.change
        )
        self.list_toggle.pack(side="left", padx=(10, 0))
        if not public:
            ttk.Button(tabs, text="Setup", command=self.epic_setup).pack(
                side="left", padx=(8, 0)
            )
        self.room_name = tk.StringVar(
            value="Lighthouse " + str(1000 + secrets.randbelow(9000))
        )
        self.searching = False
        self.search_epoch = 0
        self.rooms = []
        self.session_title = ""
        self.public = False
        self.select = ttk.Button(root, text="Select save…", command=self.pick)
        self.select.grid(row=3, column=0, sticky="w")
        self.filename = tk.Label(
            root, textvariable=self.file, bg=bg, fg="white", width=43, anchor="w"
        )
        self.filename.grid(row=3, column=1, columnspan=2)
        tk.Label(
            root, text="Host IPv4 address", bg=bg, fg="#acd0d6", font=("Segoe UI", 10)
        ).grid(row=4, column=0, columnspan=2, sticky="w")
        tk.Label(
            root, text="Guest seat", bg=bg, fg="#acd0d6", font=("Segoe UI", 10)
        ).grid(row=4, column=2, sticky="e")
        self.address = ttk.Combobox(root, textvariable=self.addr, width=43)
        self.address.grid(row=5, column=0, columnspan=2, sticky="ew", pady=4)
        self.seat = ttk.Combobox(
            root,
            textvariable=self.slot,
            values=("2", "3", "4"),
            width=6,
            state="disabled",
        )
        self.seat.grid(row=5, column=2, sticky="e")
        self.invite_hint = tk.StringVar()
        label("", 6, textvariable=self.invite_hint)
        self.token = ttk.Entry(root, textvariable=self.code, width=50, show="*")
        self.token.grid(row=7, column=0, columnspan=2, sticky="ew")
        self.copy = ttk.Button(root, text="Copy", command=self.copy_key)
        self.copy.grid(row=7, column=2, sticky="e")
        self.quick = ttk.Button(root, text="Resume latest", command=self.resume)
        self.quick.grid(row=12, column=0, sticky="w", pady=8)
        self.auto = tk.BooleanVar(value=True)
        self.prompt = tk.Checkbutton(
            root,
            variable=self.auto,
            text="Auto migration • reload from checkpoint",
            bg=bg,
            fg="#83e3d2",
            selectcolor=bg,
            activebackground=bg,
            activeforeground="white",
        )
        self.prompt.grid(row=12, column=1, columnspan=2)
        self.warning = tk.StringVar()
        label("", 8, textvariable=self.warning, wraplength=460)
        self.private_widgets = [
            w for row in range(4, 8) for w in root.grid_slaves(row=row)
        ]
        self.host_panel = tk.Frame(root, bg=bg)
        tk.Label(self.host_panel, text="Public game name", fg="#acd0d6", bg=bg).pack(
            anchor="w", pady=(12, 5)
        )
        self.name_input = ttk.Entry(
            self.host_panel, textvariable=self.room_name, width=43
        )
        self.name_input.pack(fill="x")
        tk.Label(
            self.host_panel,
            text="Players can find this name in Join. Up to four players.",
            fg="#83e3d2",
            bg=bg,
        ).pack(anchor="w", pady=12)
        self.join_panel = tk.Frame(root, bg=bg)
        self.games = tk.Listbox(
            self.join_panel,
            height=5,
            exportselection=False,
            bg="#122c36",
            fg="white",
            selectbackground="#ffc167",
            selectforeground="#0b1c25",
            font=("Segoe UI", 11),
            bd=0,
            highlightthickness=1,
            highlightbackground="#335460",
            activestyle="none",
        )
        scroll = ttk.Scrollbar(self.join_panel, command=self.games.yview)
        self.games.configure(yscrollcommand=scroll.set)
        scroll.pack(side="right", fill="y")
        self.games.pack(side="left", fill="both", expand=True)
        self.games.bind("<Double-Button-1>", lambda e: self.begin())
        self.games.bind("<Return>", lambda e: self.begin())
        self.start = tk.Button(
            root,
            text="Install and host",
            bg="#ffc167",
            fg="#0b1c25",
            bd=0,
            pady=10,
            font=("Segoe UI", 11, "bold"),
            command=self.begin,
        )
        self.start.grid(row=9, column=0, columnspan=3, sticky="ew", pady=12)
        label(
            "",
            10,
            textvariable=self.status,
            width=54,
            wraplength=390,
            fg="#83e3d2",
            height=3,
        )
        ttk.Button(root, text="Remove loader", command=self.uninstall).grid(
            row=11, column=0, sticky="w"
        )
        ttk.Button(root, text="Open profiles", command=self.profiles).grid(
            row=11, column=1
        )
        ttk.Button(root, text="Stop bridge", command=self.stop).grid(
            row=11, column=2, sticky="e"
        )
        self.nickname=tk.StringVar()
        self.crew_panel=tk.Frame(root,bg="#102a36",padx=16,pady=14)
        panel=self.crew_panel
        def crew_label(parent,txt,color,sz=10,bold=False):
            label=tk.Label(parent,text=txt,anchor="w",bg=parent["bg"],fg=color,
                           font=("Segoe UI",sz,"bold" if bold else "normal"))
            label.pack(fill="x")
            return label
        crew_label(panel,"CREW   /   4 SEATS","#ffca78",14,True)
        crew_label(panel,"Your display name","#acd0d6")
        self.nickname_input=ttk.Entry(panel,textvariable=self.nickname,width=25)
        self.nickname_input.pack(fill="x",pady=(4,0))
        crew_label(panel,"Optional   /   16 characters","#97b5c3",9)
        self.crew_cards=[]
        for i in range(1,5):
            card=tk.Frame(panel,bg=bg,padx=10,pady=6)
            card.pack(fill="x",pady=(10,0))
            self.crew_cards.append((crew_label(card,f"P{i}    Open seat","#f1faf9",11,True),
                crew_label(card,"Host" if i==1 else "Guest","#83e3d2",9),
                crew_label(card,"","#acd0d6",9)))
        crew_label(panel,"F7   /   Toggle crew compass","#ffca78",9)
        self.crew_panel.grid(row=0,column=3,rowspan=13,sticky="ns",padx=(18,0))
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.change()

    def epic_setup(self):
        if self.proc:
            return
        import epic_sdk

        window = tk.Toplevel(self.root)
        window.title("Epic Online Services • CaretakerCoop")
        window.transient(self.root)
        window.grab_set()
        body = ttk.Frame(window, padding=18)
        body.pack()
        ttk.Label(
            body,
            text="Enter the CaretakerCoop public game client from the Epic Developer Portal.\nUse a player client with Connect and P2P only. Never enter an account password or server key.",
            wraplength=460,
        ).grid(row=0, column=0, columnspan=2, sticky="w", pady=8)
        entries = {}
        for i, (name, caption) in enumerate(
            zip(
                epic_sdk.FIELDS,
                (
                    "Product ID",
                    "Sandbox ID",
                    "Deployment ID",
                    "Client ID",
                    "Client secret",
                ),
            ),
            1,
        ):
            ttk.Label(body, text=caption).grid(
                row=i, column=0, sticky="w", padx=6, pady=5
            )
            field = ttk.Entry(
                body, width=48, show="*" if name == "client_secret" else ""
            )
            field.grid(row=i, column=1)
            entries[name] = field
        note = tk.StringVar(
            value="Save downloads the verified Epic runtime if needed (20 MB). Client settings are encrypted for this Windows user."
        )
        ttk.Label(body, textvariable=note, wraplength=455).grid(
            row=6, column=0, columnspan=2, pady=10
        )

        def save():
            from concurrent.futures import ThreadPoolExecutor

            client = {k: f.get().strip() for k, f in entries.items()}
            directory = PROFILES / "Epic"
            try:
                epic_sdk.validate(client)
            except ValueError as exc:
                note.set(str(exc))
                return
            note.set("Checking and installing Epic runtime files…")
            submit.configure(state="disabled")
            pool = ThreadPoolExecutor(max_workers=1)
            result = pool.submit(epic_sdk.install_runtime, directory)
            pool.shutdown(wait=False)

            def finish():
                if not result.done():
                    window.after(100, finish)
                    return
                try:
                    result.result()
                    epic_sdk.save_settings(directory, client)
                except Exception as exc:
                    note.set(str(exc))
                    submit.configure(state="normal")
                    return
                window.destroy()
                if not self.online:
                    self.epic_var.set(True)
                    self.change()
                self.status.set("Epic relay configured. Choose Host or Join to play.")

            finish()

        submit = ttk.Button(body, text="Save client settings", command=save)
        submit.grid(row=7, column=1, sticky="e")
        ttk.Button(body, text="Cancel", command=window.destroy).grid(
            row=7, column=0, sticky="w"
        )

    def profiles(self):
        PROFILES.mkdir(parents=True, exist_ok=True)
        os.startfile(PROFILES)

    def change(self):
        if self.proc:
            self.mode.set(self.sessionmode)
            self.epic_var.set(self.online)
            self.listed.set(self.public)
            return
        self.search_epoch += 1
        self.online = self.epic_var.get()
        self.public = self.online and self.listed.get()
        self.list_toggle.configure(state="normal" if self.online else "disabled")
        self.host_panel.grid_remove()
        self.join_panel.grid_remove()
        self.name_input.configure(state="normal")
        for w in self.private_widgets:
            if self.public:
                w.grid_remove()
            else:
                w.grid()
        self.select.configure(text="Select save…", command=self.pick)
        self.warning.set(
            "Guests receive a world copy. Invite trusted friends only.\nAuto migration restarts Voyage. Unsaved progress can be lost."
        )
        self.invite_hint.set(
            "Epic invitation    /    relay only"
            if self.online
            else "Private invitation    /    TCP 47836"
        )
        self.prompt.configure(state="normal")
        guest = self.mode.get() == "Join"
        local = lan_addresses()
        self.address.configure(values=[] if guest else local + ["0.0.0.0"])
        self.addr.set("" if guest else local[0] if len(local) == 1 else "0.0.0.0")
        self.address.configure(state="disabled" if self.online else "normal")
        if self.online:
            self.addr.set("Epic handles routing")
        self.copy.configure(text="Paste" if guest else "Copy")
        self.source = None
        self.file.set(
            "Enter the host’s invitation"
            if guest
            else (
                "Choose a migration.sav"
                if self.mode.get() == "Take over"
                else "Choose an original or co-op checkpoint"
            )
        )
        self.code.set("" if guest else self.world + "-" + secrets.token_hex(32))
        self.token.configure(state="normal" if guest else "readonly")
        self.select.configure(state="disabled" if guest else "normal")
        self.seat.configure(state="readonly" if guest else "disabled")
        self.start.configure(
            text="Install and join" if guest else "Install and host", state="normal"
        )
        self.quick.configure(
            state="disabled" if guest else "normal",
            text=(
                "Use latest copy" if self.mode.get() == "Take over" else "Resume latest"
            ),
        )
        self.status.set(
            "Paste the invitation and choose a free seat. Enter the LAN address separately if needed."
            if guest
            else (
                "Stop the old host first. Use the newest received checkpoint and share a new invitation."
                if self.mode.get() == "Take over"
                else "Select a save before copying your invitation. Each guest needs a different seat."
            )
        )

        if self.online:
            self.status.set(
                "Epic Connect uses a device identity. No port forwarding needed. "
                + (
                    "Paste your Epic invitation."
                    if guest
                    else "Start hosting before copying the invitation."
                )
            )
        if self.public:
            panel = self.join_panel if guest else self.host_panel
            panel.grid(row=4, column=0, columnspan=3, rowspan=4, sticky="nsew", pady=6)
            if guest:
                self.select.configure(
                    text="Refresh", command=self.refresh, state="normal"
                )
                self.file.set("Public games   •   4 players max")
                self.warning.set(
                    "Join hosts you trust. Their world will load on your PC.\nIf promoted, you will host this public game."
                )
                self.start.configure(text="Join game", state="disabled")
                self.rooms = []
                self.games.delete(0, tk.END)
                self.refresh()
            else:
                self.warning.set(
                    "Anyone can join and receive a world copy. Use a test save.\nTurn off Public to invite only people you trust."
                )
                self.start.configure(text="Host public game")
                self.status.set(
                    "Choose a save and a game name. No invite code required."
                )

    def room_task(self, dest=()):
        from concurrent.futures import ThreadPoolExecutor

        if self.searching or self.proc:
            return
        self.searching = True
        self.search_epoch += 1
        epoch = self.search_epoch
        self.select.configure(state="disabled")
        self.start.configure(state="disabled")
        self.status.set(
            "Reserving a seat…"
            if dest
            else (
                "Looking for games on Epic…"
                if (PROFILES / "Epic" / epic_sdk.DLL).is_file()
                else "Setting up Epic and checking for games…"
            )
        )
        pool = ThreadPoolExecutor(max_workers=1)
        job = pool.submit(epic_rooms.query, PROFILES, __file__, FLAGS, dest)
        pool.shutdown(wait=False)

        def finish():
            if not job.done():
                self.root.after(120, finish)
                return
            self.searching = False
            if self.proc:
                return
            if self.search_epoch != epoch:
                self.refresh()
                return
            self.select.configure(state="normal")
            try:
                result = job.result()
                if dest:
                    slot, code = result
                    if slot not in (2, 3, 4) or epic_pipe.parse(code)[0] != dest[0]:
                        raise ValueError("Invalid host response")
                    self.slot.set(str(slot))
                    self.code.set(code)
                    self.start.configure(state="normal")
                    self.begin(reserved=True)
                    return
                chosen = self.games.curselection()
                selected = self.rooms[chosen[0]] if chosen and self.rooms else None
                self.rooms = result
                self.games.delete(0, tk.END)
                for name, owner, room in result:
                    self.games.insert(
                        tk.END, f"  {name}     •     {owner[-6:].upper()}"
                    )
                if result:
                    if selected in result:
                        self.games.selection_set(result.index(selected))
                    elif selected is None and len(result) == 1:
                        self.games.selection_set(0)
                    self.start.configure(state="normal")
                self.status.set(
                    "Select a game and click Join game."
                    if result
                    else "No public games yet. This list refreshes automatically."
                )
            except Exception as exc:
                self.status.set(str(exc))
                if self.rooms:
                    self.start.configure(state="normal")
                return
            self.root.after(
                15000 if result else 6000,
                lambda: self.refresh() if self.search_epoch == epoch else None,
            )

        finish()

    def refresh(self):
        if self.public and self.mode.get() == "Join" and not self.proc:
            self.room_task()

    def resume(self):
        if self.proc:
            return
        pattern = (
            "crew_*_[234]/Crew/migration.sav"
            if self.mode.get() == "Take over"
            else "crew_*_1/Saved/SaveGames/CC_Checkpoint.sav"
        )
        src = latest(pattern)
        if not src:
            self.status.set("No checkpoint found. Choose a world manually.")
            return
        self.choose(src)

    def pick(self):
        if self.proc:
            return
        takeover = self.mode.get() == "Take over"
        initial = SINGLE / "SaveGames"
        if takeover:
            try:
                initial = detect()[1] / "ue4ss/Mods/CaretakerCoop/io"
            except Exception as e:
                self.status.set(str(e))
                return
        elif PROFILES.exists() and list(
            PROFILES.glob("crew_*_1/Saved/SaveGames/CC_Checkpoint.sav")
        ):
            initial = PROFILES
        name = filedialog.askopenfilename(
            initialdir=initial, filetypes=[("Voyage world", "*.sav")]
        )
        if not name:
            return
        self.choose(Path(name))

    def choose(self, src):
        takeover = self.mode.get() == "Take over"
        try:
            check_save(src)
            if takeover and src.name != "migration.sav":
                raise ValueError("Choose a guest migration.sav")
        except Exception as e:
            self.status.set(str(e))
            return
        m = re.search(r"crew_([0-9a-f]{16})_[1-4]", str(src))
        self.world = m[1] if m else secrets.token_hex(8)
        self.code.set(self.world + "-" + secrets.token_hex(32))
        self.source = src
        self.file.set(
            src.name
            + "  "
            + time.strftime("%d %b %H:%M", time.localtime(src.stat().st_mtime))
        )
        self.status.set(
            f"World {self.world} selected. Share the new invitation and host LAN address privately."
        )
        if self.public:
            self.status.set(
                "Ready to host. Players will find your game by name in Join."
            )
        elif self.online:
            self.status.set(
                "Start hosting, then copy your private Epic invitation. Epic Connect uses a device identity."
            )

    def copy_key(self):
        if self.online:
            try:
                if self.mode.get() == "Join":
                    if self.proc:
                        return
                    value = self.root.clipboard_get().strip()
                    epic_pipe.parse(value)
                    self.code.set(value)
                    self.status.set("Epic invitation ready. Choose an available seat.")
                elif (
                    self.proc
                    and (self.channel / "epic.user").is_file()
                    and (self.channel / "ready").is_file()
                ):
                    value = epic_pipe.invite(
                        (self.channel / "epic.user").read_text(), self.world, self.key
                    )
                    self.root.clipboard_clear()
                    self.root.clipboard_append(value)
                    self.status.set(
                        "Private Epic invitation copied. Share only with trusted players."
                    )
                else:
                    self.status.set(
                        "Start hosting and wait for Epic Connect before copying."
                    )
            except (ValueError, tk.TclError, OSError):
                self.status.set("Check the complete Epic invitation.")
            return
        if self.mode.get() == "Join":
            if self.proc:
                return
            try:
                addr, code = invitation(
                    self.root.clipboard_get(), self.addr.get() or "0.0.0.0"
                )
                if not addr.is_unspecified:
                    self.addr.set(str(addr))
                self.code.set(code)
                self.status.set(
                    "Choose a free seat and join."
                    if self.addr.get()
                    else "Enter the host’s LAN IPv4 address."
                )
            except (ValueError, tk.TclError):
                self.status.set("Copy a complete invitation from your host first.")
            return
        if self.mode.get() != "Join" and not self.source:
            self.status.set("Choose a save first. Each world has its own invitation.")
            return
        try:
            addr, code = invitation(self.code.get(), self.addr.get())
        except ValueError as e:
            self.status.set(str(e))
            return
        prefix = "" if addr.is_unspecified or addr.is_loopback else str(addr) + "/"
        self.root.clipboard_clear()
        self.root.clipboard_append(prefix + code)
        self.status.set(
            "Invitation and LAN address copied. Share only with trusted players."
            if prefix
            else "Invitation copied. Share the host’s LAN address separately."
        )

    def uninstall(self):
        try:
            if self.proc or running():
                raise RuntimeError("Close Voyage and stop the bridge first.")
            archive = remove(detect()[1])
            self.status.set(
                "Archived in " + str(archive) if archive else "Loader absent"
            )
        except Exception as e:
            self.status.set(str(e))

    def begin(self, reserved=False):
        if self.proc:
            return
        if self.searching and self.online:
            self.status.set("Finishing the Epic search. Try again in a moment.")
            return
        try:
            if running():
                raise RuntimeError("Exit Voyage before launching co-op.")
            if not BRIDGE.is_file():
                raise RuntimeError(
                    "Missing bridge. Extract the entire launcher folder."
                )
            self.steam, self.binary = detect()
            self.player = int(self.slot.get()) if self.mode.get() == "Join" else 1
            if self.player == 1 and not self.source:
                raise ValueError("Choose a world first.")
            if self.online:
                if (
                    not epic_sdk.bundled().is_file()
                    and not (PROFILES / "Epic/client.dat").exists()
                ):
                    self.epic_setup()
                    return
                if not epic_sdk.bundled().is_file():
                    epic_session.verify(PROFILES / "Epic")
                self.session_title = ""
                if self.public:
                    if self.player == 1:
                        self.session_title = self.room_name.get().strip()
                        epic_rooms.identifier(self.session_title)
                    elif not reserved:
                        choice = self.games.curselection()
                        if not choice:
                            raise ValueError("Select an available game first.")
                        name, owner, room = self.rooms[choice[0]]
                        self.room_name.set(name)
                        self.room_task((owner, room))
                        return
                    else:
                        self.session_title = self.room_name.get()
                if self.player == 1:
                    addr = None
                    world, key = self.code.get().split("-")
                else:
                    addr, world, key = epic_pipe.parse(self.code.get())
            else:
                addr, code = invitation(self.code.get(), self.addr.get())
                self.addr.set(str(addr))
                world, key = code.split("-")
                if addr.is_multicast or (self.player != 1 and addr.is_unspecified):
                    raise ValueError("Enter the host's address.")
                addr = str(addr)
            self.status.set("Checking loader, backup and isolated profile…")
            self.root.update_idletasks()
            install(self.binary)
            self.world, self.key = world, key
            self.migrate = self.auto.get()
            self.open_session(addr)
            self.root.after(500, self.watch)
        except Exception as e:
            self.status.set(str(e))

    def open_session(self, addr):
        nick=self.nickname.get().strip() if hasattr(self,"nickname") else ""
        if nick and not re.fullmatch(r"[a-zA-Z0-9_ -]{1,16}",nick):
            raise ValueError("Display name must use 1-16 English letters, digits, spaces, underscores or hyphens.")
        self.folder, self.channel = prepare(
            self.binary, self.player, self.world, self.source
        )
        if nick:
            (self.channel/"nickname.txt").write_text(nick,encoding="ascii")
        if hasattr(self,"nickname_input"):
            self.nickname_input.configure(state="disabled")
        self.sessionmode = self.mode.get()
        if self.online:
            (self.channel / "epic.alive").touch()
            self.proc = epic_session.launch(
                self.player,
                addr,
                self.channel,
                self.folder,
                self.key,
                __file__,
                FLAGS,
                migrate=self.migrate,
                title=getattr(self, "session_title", ""),
            )
        else:
            self.proc = start_bridge(
                self.player, addr, self.channel, self.folder, self.key, self.migrate
            )
        self.prompt.configure(state="disabled")
        if getattr(self, "public", False):
            self.name_input.configure(state="disabled")
            self.select.configure(state="disabled")
        self.moving = None
        self.probe = None
        self.start.configure(state="disabled")
        self.status.set("Waiting for the host and a verified checkpoint…")
        self.launched = self.live = False
        self.waiting = time.monotonic()

    def recover(self):
        if not self.migrate or self.player == 1:
            return False
        if not self.moving:
            plan = transition(
                self.channel, self.player, self.world, self.key, self.online
            )
            if not plan:
                return False
            action, addr, key, source, planned = plan
            if action == "follow" and not planned:
                # A disconnected follower must not exit a running world until the
                # next host proves it has the new session key.
                if self.probe is None:
                    self.probe = (
                        epic_session.launch(
                            self.player,
                            addr,
                            self.channel,
                            self.folder,
                            key,
                            __file__,
                            FLAGS,
                            probe=True,
                        )
                        if self.online
                        else subprocess.Popen(
                            bridge_command(
                                self.player, addr, self.channel, self.folder
                            ),
                            env={**os.environ, "CC_KEY": key, "CC_PROBE": "1"},
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                            creationflags=FLAGS,
                        )
                    )
                    self.probed = (addr, key)
                    return False
                if self.probe.poll() is None:
                    return False
                ok = self.probe.returncode == 0 and self.probed == (addr, key)
                self.probe = None
                if not ok:
                    return False
            self.moving = plan
            self.exit_at = None
            self.requested = time.monotonic()
            self.status.set(
                "Host migration • closing this co-op world and restoring the last checkpoint…"
            )
        if running():
            if self.launched:
                (self.channel / "restart").touch()
            if time.monotonic() - self.requested > 40:
                self.status.set(
                    "Migration is waiting for Voyage to exit. Check the game window."
                )
            return True
        if self.exit_at is None:
            self.exit_at = time.monotonic() + 4
            (self.channel / "stop").touch()
            return True
        if self.proc.poll() is None or time.monotonic() < self.exit_at:
            return True
        persist(self.folder, self.channel)
        action, addr, key, source, _ = self.moving
        if action == "promote":
            self.player = 1
            self.source = source
            self.mode.set("Host")
            self.file.set("Migrated checkpoint • " + self.world)
            self.token.configure(state="readonly")
            self.copy.configure(text="Copy")
            self.address.configure(values=lan_addresses() + ["0.0.0.0"])
            self.select.configure(state="normal")
            self.seat.configure(state="disabled")
            self.quick.configure(state="normal", text="Resume latest")
            self.start.configure(text="Install and host")
            if getattr(self, "public", False):
                self.join_panel.grid_remove()
                self.host_panel.grid(
                    row=4, column=0, columnspan=3, rowspan=4, sticky="nsew", pady=6
                )
                self.select.configure(text="Select save…", command=self.pick)
                self.start.configure(text="Host public game")
                self.warning.set(
                    "Anyone can join this public game and receive a world copy."
                )
        self.key = key
        self.addr.set("Epic handles routing" if self.online else addr)
        if self.online and self.player == 1:
            addr = None
        self.code.set(
            epic_pipe.invite(addr, self.world, key)
            if self.online and addr
            else self.world + "-" + key
        )
        try:
            self.open_session(addr)
        except Exception:
            self.unlock()
            raise
        return True

    def update_crew(self, active):
        if not hasattr(self,"crew_cards"):
            return
        self.nickname_input.configure(state="disabled" if active else "normal")
        rows=crew_rows(self.channel,self.player,self.nickname.get().strip()) if active else [
            ("Open seat","Host" if i==1 else "Guest","") for i in range(1,5)]
        for i,(card,(name,status,stats)) in enumerate(zip(self.crew_cards,rows),1):
            card[0].configure(text=f"P{i}    {name}")
            card[1].configure(text=status)
            card[2].configure(text=stats)

    def unlock(self):
        self.update_crew(False)
        self.proc = None
        self.start.configure(state="normal")
        self.prompt.configure(state="normal")
        if getattr(self, "public", False):
            self.name_input.configure(state="normal")
            self.select.configure(state="normal")
            if self.mode.get() == "Join":
                self.root.after(5000, self.refresh)
            else:
                self.code.set(self.world + "-" + secrets.token_hex(32))

    def watch(self):
        if not self.proc:
            return
        try:
            if self.online:
                (self.channel / "epic.alive").touch()
            self.update_crew(True)
            if self.recover():
                self.root.after(1000, self.watch)
                return
            if self.proc.poll() is not None:
                self.unlock()
                if self.online and not (self.channel / "retired").exists():
                    error = self.channel / "epic.error"
                    self.status.set(
                        "Epic relay stopped. "
                        + (error.read_text() if error.exists() else "See bridge.log.")
                    )
                    return
                self.status.set(
                    "Backup host unreachable. Hosting stopped to avoid two active hosts. Exit Voyage before recovering."
                    if (self.channel / "retired").exists()
                    else "Bridge stopped. See the profile’s bridge.log."
                )
                return
            persist(self.folder, self.channel)
            if (
                not self.launched
                and (self.channel / "ready").exists()
                and (not self.online or (self.channel / "epic.user").exists())
            ):
                if running():
                    raise RuntimeError("Exit the active Voyage session first.")
                launch(self.steam, self.folder, self.player)
                self.launched = True
                self.status.set(
                    "Starting Voyage. Review the Mods detected prompt if it appears."
                )
            elif not self.launched and time.monotonic() - self.waiting > 12:
                self.status.set(
                    "Waiting for Epic Connect or the public game…"
                    if getattr(self, "public", False)
                    else (
                        "Waiting for Epic Connect or the host. Check the invitation and seat."
                        if self.online
                        else "Still waiting. Check the invitation and address, and choose a free seat. Stop the bridge to make changes."
                    )
                )
            elif self.launched:
                if running():
                    self.live = True
                    self.status.set(status_text(self.player, self.channel, self.folder))
                elif self.live:
                    self.stop()
                    return
        except Exception as e:
            self.status.set(str(e))
        self.root.after(1000, self.watch)

    def stop(self):
        if self.proc:
            if running():
                self.status.set("Exit Voyage first to stop synchronization safely.")
                return False
            (self.channel / "stop").touch()
            try:
                self.proc.wait(timeout=9)
            except subprocess.TimeoutExpired:
                self.status.set("Waiting for bridge shutdown.")
                return False
            self.unlock()
            persist(self.folder, self.channel)
            self.status.set("Bridge stopped. Checkpoints are in your profile.")
        return True

    def close(self):
        if self.stop():
            self.root.destroy()


def self_test():
    """Run without opening a window, connecting, or touching the Steam library."""
    global SINGLE, PROFILES, DATA
    key = subprocess.check_output(
        [BRIDGE, "key"], creationflags=FLAGS, text=True
    ).strip()
    if not re.fullmatch("[0-9a-f]{64}", key):
        raise RuntimeError("Bridge startup failed")
    with tempfile.TemporaryDirectory() as d:
        scratch = Path(d)
        old_data = DATA
        DATA = scratch
        PROFILES = scratch / "CaretakerCoop"
        SINGLE = scratch / "original"
        binary = scratch / "Binaries/Win64"
        binary.mkdir(parents=True)
        src = scratch / "sample.sav"
        src.write_bytes(bytes.fromhex("c1832a9e") + bytes(512))
        install(binary)
        folder, channel = prepare(binary, 1, "abcde12345abcdef", src)
        if not installed(binary) or digest(
            folder / "Saved/SaveGames/CC_World.sav"
        ) != digest(src):
            raise RuntimeError("Installer failed")
        remove(binary)
        if installed(binary):
            raise RuntimeError("Uninstall failed")
        DATA = old_data


if __name__ == "__main__":
    if sys.argv[1:2] == ["--rooms"]:
        epic_rooms.query_worker(PROFILES / "Epic", sys.argv[2:])
    elif sys.argv[1:2] in (["--epic-worker"], ["--epic-probe"]):
        epic_session.worker(
            BRIDGE,
            PROFILES,
            detect()[1],
            FLAGS,
            sys.argv[2:],
            probe=sys.argv[1] == "--epic-probe",
        )
    elif sys.argv[1:] == ["--self-test"]:
        self_test()
    else:
        root = tk.Tk()
        show, notice = True, ""
        if sys.argv[1:2] == ["--from-updater"]:
            if "--offline" in sys.argv:
                notice = "Update check unavailable. Using the local version."
            elif "--failed" in sys.argv:
                notice = "Update failed. Kept the last working version."
        elif getattr(sys, "frozen", False) and (ROOT / "signed-updates").is_file():
            show, notice = updates.run(root, PROFILES / "Updates")
        if show:
            window = Launcher(root)
            if notice:
                window.status.set(notice)
            root.deiconify()
            root.mainloop()
        else:
            root.destroy()
