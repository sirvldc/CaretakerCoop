"""Signed GitHub updates for the Windows launcher. Workers never call this module's run()."""

from pathlib import Path
import ctypes as c
import hashlib, json, os, re, secrets, subprocess, tempfile, time
import urllib.parse, urllib.request

VERSION = "0.4.13"
EXE = "CaretakerCoop-Windows-x64.exe"
REPO = "sirvldc/CaretakerCoop"
API = f"https://api.github.com/repos/{REPO}/releases?per_page=50"
PUBLIC = bytes.fromhex(
    "4543533120000000c1b021ea0e956c19d6bfd7b41bf86b3abc48b9b6069440e83421a1a47a7ec2140b042948433dc57319f36451908ded883074fdf8a73a5d429982c4c3585de232"
)
MAX_SIZE = 200 * 1024 * 1024


def version(value):
    if not isinstance(value, str) or not re.fullmatch(
        r"(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", value
    ):
        raise ValueError("Invalid version")
    return tuple(map(int, value.split(".")))


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def payload(version, size, sha256):
    return hashlib.sha256(
        f"{REPO}\n{EXE}\n{version}\n{size}\n{sha256}\n".encode("ascii")
    ).digest()


def verify(message_hash, signature):
    api = c.WinDLL("bcrypt")
    provider, key = c.c_void_p(), c.c_void_p()
    if api.BCryptOpenAlgorithmProvider(c.byref(provider), "ECDSA_P256", None, 0):
        raise OSError("Windows signature service unavailable")
    try:
        if api.BCryptImportKeyPair(
            provider, None, "ECCPUBLICBLOB", c.byref(key), PUBLIC, len(PUBLIC), 0
        ):
            raise ValueError("Invalid verification key")
        if api.BCryptVerifySignature(
            key, None, message_hash, len(message_hash), signature, len(signature), 0
        ):
            raise ValueError("Invalid update signature")
    finally:
        if key:
            api.BCryptDestroyKey(key)
        api.BCryptCloseAlgorithmProvider(provider, 0)


def parse(raw):
    if len(raw) > 2048:
        raise ValueError("Oversized metadata")
    data = json.loads(raw)
    if not isinstance(data, dict) or set(data) != {
        "version",
        "sha256",
        "size",
        "signature",
    }:
        raise ValueError("Malformed update")
    version(data["version"])
    size = data["size"]
    if type(size) != int or not 0 < size <= MAX_SIZE:
        raise ValueError("Invalid size")
    sig = data.pop("signature")
    if not re.fullmatch("[a-f0-9]{128}", sig) or not re.fullmatch(
        "[a-f0-9]{64}", data["sha256"]
    ):
        raise ValueError("Invalid digest or signature")
    verify(payload(**data), bytes.fromhex(sig))
    return data


class GitHubOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        url = urllib.parse.urlsplit(newurl)
        if url.scheme != "https" or url.netloc not in (
            "github.com",
            "api.github.com",
            "release-assets.githubusercontent.com",
            "objects.githubusercontent.com",
        ):
            raise ValueError("Unexpected update redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url, timeout):
    req = urllib.request.Request(
        url, headers={"User-Agent": f"CaretakerCoop/{VERSION}"}
    )
    return urllib.request.build_opener(GitHubOnly()).open(req, timeout=timeout)


def latest(releases, current):
    if not isinstance(releases, list):
        raise ValueError("Invalid release feed")
    best = version(current)
    found = None
    for item in releases:
        if not isinstance(item, dict) or item.get("draft") is not False:
            continue
        tag = item.get("tag_name", "")
        if not isinstance(tag, str) or not tag.startswith("v"):
            continue
        try:
            v = version(tag[1:])
        except ValueError:
            continue
        if v <= best:
            continue
        assets = {
            a.get("name")
            for a in item.get("assets", [])
            if a.get("state") == "uploaded"
        }
        if {"update.json", EXE} <= assets:
            best, found = v, tag[1:]
    return found


def matches(path, meta):
    return (
        path.is_file()
        and path.resolve() == path.absolute()
        and path.stat().st_size == meta["size"]
        and digest(path) == meta["sha256"]
    )


def cached(folder, current):
    candidates = []
    for manifest in folder.glob("cc-*/update.json"):
        try:
            if (
                manifest.resolve() != manifest.absolute()
                or manifest.stat().st_size > 2048
            ):
                continue
            meta = parse(manifest.read_bytes())
            if version(meta["version"]) > version(current):
                candidates.append(
                    (version(meta["version"]), manifest.parent / EXE, meta)
                )
        except (OSError, ValueError, TypeError, RecursionError):
            continue
    for _, path, meta in sorted(candidates, reverse=True):
        try:
            if matches(path, meta):
                return path, meta["version"]
        except OSError:
            continue
    return None, current


def independent():
    return {**os.environ, "PYINSTALLER_RESET_ENVIRONMENT": "1"}


def self_test(exe):
    subprocess.run(
        [str(exe), "--self-test"],
        cwd=exe.parent,
        env=independent(),
        timeout=100,
        check=True,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )


def activate(stage, destination, meta):
    # Windows can keep the self-tested executable open for a moment after
    # process exit. Never overwrite another installation or skip verification.
    for attempt in range(8):
        try:
            stage.rename(destination)
            return
        except PermissionError as exc:
            if getattr(exc, "winerror", None) not in (5, 32, 33) or attempt == 7:
                raise
            time.sleep(min(.05 * 2**attempt, .5))
            if stage.resolve() != stage.absolute() or not matches(stage / EXE, meta):
                raise ValueError("Update changed before activation") from exc


def download(folder, target, progress):
    version(target)
    base = f"https://github.com/{REPO}/releases/download/v{target}/"
    with fetch(base + "update.json", 10) as stream:
        raw = stream.read(2049)
    meta = parse(raw)
    if meta["version"] != target:
        raise ValueError("Mismatched release")
    folder.mkdir(parents=True, exist_ok=True)
    if folder.resolve() != folder.absolute():
        raise ValueError("Redirected update directory")
    with tempfile.TemporaryDirectory(dir=folder, prefix="staging-") as tmp:
        stage = Path(tmp)
        exe = stage / EXE
        total = 0
        deadline = time.monotonic() + 300
        with fetch(base + EXE, 20) as stream, exe.open("xb") as f:
            while True:
                block = stream.read(256 * 1024)
                if not block:
                    break
                total += len(block)
                if total > meta["size"] or time.monotonic() > deadline:
                    raise ValueError("Invalid download")
                f.write(block)
                progress(f"Downloading v{target}   {total*100//meta['size']}%")
        if not matches(exe, meta):
            raise ValueError("Update digest mismatch")
        progress(f"Testing v{target}…")
        self_test(exe)
        if not matches(exe, meta):
            raise ValueError("Update changed during verification")
        (stage / "update.json").write_bytes(raw)
        destination = folder / ("cc-" + target + "-" + secrets.token_hex(5))
        activate(stage, destination, meta)
        return destination / EXE


def resolve(folder, current, progress):
    previous = None
    try:
        previous, current = cached(folder, current)
        progress(f"Checking for updates   •   v{current}")
        with fetch(API, 5) as feed:
            raw = feed.read(2_000_001)
        if len(raw) > 2_000_000:
            raise ValueError("Release feed too large")
        target = latest(json.loads(raw), current)
    except Exception:
        return previous, "Update check unavailable. Using the local version."
    if target:
        try:
            progress(f"Verifying v{target}…")
            return download(folder, target, progress), ""
        except Exception:
            return previous, "Update failed. Kept the last working version."
    return previous, ""


def launch(path, notice):
    # The network request can take several seconds after the initial cache scan.
    # Check the on-disk executable again immediately before handing over.
    raw = (path.parent / "update.json").read_bytes()
    if not matches(path, parse(raw)):
        raise ValueError("Update changed before launch")
    args = [str(path), "--from-updater"]
    if notice:
        args.append("--offline" if notice.startswith("Update check") else "--failed")
    return subprocess.Popen(args, cwd=path.parent, env=independent())


def run(root, folder):
    """Splash is only shown by the user's normal entry point."""
    import queue, threading, tkinter as tk

    root.withdraw()
    popup = tk.Toplevel(root, bg="#0b1c25", padx=28, pady=24)
    popup.title("CaretakerCoop")
    popup.resizable(False, False)
    text = tk.StringVar(value="Checking for updates…")
    tk.Label(
        popup,
        text="CARETAKER  /  CO-OP",
        font=("Segoe UI", 16, "bold"),
        fg="#ffca78",
        bg="#0b1c25",
    ).pack(anchor="w")
    tk.Label(
        popup,
        textvariable=text,
        font=("Segoe UI", 10),
        width=42,
        anchor="w",
        bg="#0b1c25",
        fg="#83e3d2",
    ).pack(pady=(8, 0))
    events = queue.Queue()
    result = []

    def work():
        events.put(resolve(folder, VERSION, events.put))

    def poll():
        while not events.empty():
            item = events.get()
            if isinstance(item, str):
                text.set(item)
            else:
                result.append(item)
                popup.destroy()
                return
        popup.after(80, poll)

    threading.Thread(target=work, daemon=True).start()
    popup.after(80, poll)
    root.wait_window(popup)
    if not result:
        return False, ""
    path, notice = result[0]
    if path:
        try:
            launch(path, notice)
            return False, ""
        except (OSError, ValueError, TypeError, RecursionError):
            notice = "Could not launch update. Using the original version."
    return True, notice
