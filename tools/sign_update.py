"""Developer-only Windows release signing. Never distribute the private key."""

from contextlib import contextmanager
import ctypes as c
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from epic_sdk import protect

SECRET = ROOT / ".local/release-signing/p256.key"


def ok(code):
    if code:
        raise RuntimeError(f"Windows CNG signing error {code & 0xffffffff:x}")


@contextmanager
def pair(path, new=False):
    api = c.WinDLL("bcrypt")
    provider, key = c.c_void_p(), c.c_void_p()
    ok(api.BCryptOpenAlgorithmProvider(c.byref(provider), "ECDSA_P256", None, 0))
    try:
        if new:
            if path.exists():
                raise FileExistsError("Refusing to overwrite an existing signing key")
            ok(api.BCryptGenerateKeyPair(provider, c.byref(key), 256, 0))
            ok(api.BCryptFinalizeKeyPair(key, 0))
            blob = c.create_string_buffer(104)
            used = c.c_ulong()
            ok(
                api.BCryptExportKey(
                    key, None, "ECCPRIVATEBLOB", blob, len(blob), c.byref(used), 0
                )
            )
            if used.value != 104:
                raise ValueError("Unexpected signing key format")
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as f:
                f.write(protect(blob.raw))
        else:
            data = protect(path.read_bytes(), True)
            ok(
                api.BCryptImportKeyPair(
                    provider, None, "ECCPRIVATEBLOB", c.byref(key), data, len(data), 0
                )
            )
        yield api, key
    finally:
        if key:
            api.BCryptDestroyKey(key)
        api.BCryptCloseAlgorithmProvider(provider, 0)


def initialize(path):
    with pair(path, True) as (api, key):
        blob = c.create_string_buffer(72)
        used = c.c_ulong()
        ok(
            api.BCryptExportKey(
                key, None, "ECCPUBLICBLOB", blob, len(blob), c.byref(used), 0
            )
        )
        if used.value != 72 or blob.raw[:4] != b"ECS1":
            raise ValueError("Expected public P-256 key")
        return blob.raw.hex()


def sign(path, digest):
    with pair(path) as (api, key):
        sig = c.create_string_buffer(64)
        used = c.c_ulong()
        ok(
            api.BCryptSignHash(
                key, None, digest, len(digest), sig, len(sig), c.byref(used), 0
            )
        )
        if used.value != 64:
            raise ValueError("Invalid signature length")
        return sig.raw.hex()


def release(dist):
    import updates

    exe = dist / updates.EXE
    data = dict(
        version=updates.VERSION, size=exe.stat().st_size, sha256=updates.digest(exe)
    )
    data["signature"] = sign(SECRET, updates.payload(**data))
    raw = (json.dumps(data, sort_keys=True, indent=2) + "\n").encode()
    updates.parse(raw)
    (dist / "update.json").write_bytes(raw)
    print("Signed update for", data["version"])


if __name__ == "__main__":
    if sys.argv[1:] == ["--initialize"]:
        print("Public verification key", initialize(SECRET))
    else:
        raise SystemExit("Use --initialize once for a new project only")
