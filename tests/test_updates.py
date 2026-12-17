"""Offline release checks. No executable downloaded from a network is run here."""

from pathlib import Path
import io, json, os, sys, tempfile, unittest, hashlib
from unittest.mock import patch

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import updates as u
from tools import sign_update as signing


def release(v, draft=False):
    return {
        "draft": draft,
        "tag_name": "v" + v,
        "prerelease": True,
        "assets": [{"name": n, "state": "uploaded"} for n in ("update.json", u.EXE)],
    }


class Versions(unittest.TestCase):
    def test_temporary_windows_lock(self):
        locked = PermissionError("locked")
        locked.winerror = 32
        with tempfile.TemporaryDirectory() as tmp:
            stage = Path(tmp).resolve()
            with patch.object(Path, "rename", side_effect=[locked, None]) as rename, patch.object(
                u, "matches", return_value=True
            ) as check, patch.object(u.time, "sleep"):
                u.activate(stage, stage.parent / "release", {})
                self.assertEqual(rename.call_count, 2)
                check.assert_called_once_with(stage / u.EXE, {})
            with patch.object(Path, "rename", side_effect=locked) as rename, patch.object(
                u, "matches", return_value=False
            ), patch.object(u.time, "sleep"):
                with self.assertRaises(ValueError):
                    u.activate(stage, stage.parent / "release", {})
                self.assertEqual(rename.call_count, 1)

    def test_numeric_and_prereleases(self):
        items = [release(v) for v in ("0.10.2", "0.9.9", "0.99.0-test", "../1.0.0")]
        items.append(release("8.0.0", True))
        partial = release("5.0.0")
        partial["assets"].pop()
        self.assertEqual(u.latest(items + [partial], "0.9.4"), "0.10.2")
        self.assertIsNone(u.latest(items, "0.10.2"))
        self.assertIsNone(u.latest(items, "1.0.0"))

    def test_redirect(self):
        for url in (
            "http://github.com/x",
            "https://github.com.attacker.invalid/a",
            "file:///x",
        ):
            with self.assertRaises(ValueError):
                u.GitHubOnly().redirect_request(None, None, 302, "", {}, url)


@unittest.skipUnless(os.name == "nt", "uses Windows CNG and DPAPI")
class Update(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name) / "Updates"
        self.key = Path(temp.name) / "fixture.key"
        public = bytes.fromhex(signing.initialize(self.key))
        self.override = patch.object(u, "PUBLIC", public)
        self.override.start()
        self.addCleanup(self.override.stop)
        self.content = b"mock candidate"
        self.meta = self.make("0.4.3")
        self.files = {}
        self.offer(self.meta, self.content)
        request = patch.object(
            u, "fetch", side_effect=lambda url, timeout: io.BytesIO(self.files[url])
        )
        self.request = request.start()
        self.addCleanup(request.stop)
        check = patch.object(u, "self_test")
        self.check = check.start()
        self.addCleanup(check.stop)

    def make(self, v):
        meta = dict(
            version=v,
            size=len(self.content),
            sha256=hashlib.sha256(self.content).hexdigest(),
        )
        meta["signature"] = signing.sign(self.key, u.payload(**meta))
        return meta

    def offer(self, meta, content):
        v = meta["version"]
        base = f"https://github.com/{u.REPO}/releases/download/v{v}/"
        self.files = {
            u.API: json.dumps([release(v)]).encode(),
            base + "update.json": json.dumps(meta).encode(),
            base + u.EXE: content,
        }

    def resolve(self):
        return u.resolve(self.folder, "0.4.2", lambda msg: None)

    def test_install_then_offline(self):
        path, notice = self.resolve()
        self.assertFalse(notice)
        self.assertEqual(path.read_bytes(), self.content)
        self.check.assert_called_once()
        self.request.reset_mock()
        self.assertEqual(self.resolve(), (path, ""))
        self.request.assert_called_once()
        self.request.side_effect = TimeoutError
        self.assertEqual(self.resolve()[0], path)
        self.check.assert_called_once()

    def test_cached_corruption(self):
        path, _ = self.resolve()
        path.write_bytes(b"corruption")
        self.request.side_effect = OSError
        self.assertIsNone(self.resolve()[0])

    def test_interrupted_and_tampered(self):
        for content in (b"partial", self.content + b"extra", b"x" * len(self.content)):
            self.offer(self.meta, content)
            self.assertIsNone(self.resolve()[0])
        self.assertEqual(list(self.folder.iterdir()), [])
        self.check.assert_not_called()

    def test_reject_tampered_metadata(self):
        for changes in (
            {"version": "9.0.0"},
            {"size": 1},
            {"sha256": "0" * 64},
            {"signature": "0" * 128},
            {"url": "https://example.org"},
            {"size": u.MAX_SIZE + 1},
        ):
            meta = {**self.meta, **changes}
            with self.assertRaises(ValueError):
                u.parse(json.dumps(meta).encode())
            self.offer(meta, self.content)
            self.assertIsNone(self.resolve()[0])
        self.check.assert_not_called()

    def test_fallback_to_previous_verified_version(self):
        old, _ = self.resolve()
        self.assertTrue(old.is_file())
        self.offer(self.make("0.4.4"), self.content)
        self.check.side_effect = RuntimeError
        path, notice = self.resolve()
        self.assertTrue(notice)
        self.assertEqual(path, old)
        self.assertEqual(old.read_bytes(), self.content)
        self.assertEqual(len(list(self.folder.iterdir())), 1)

    def test_no_downgrade(self):
        self.offer(self.make("0.4.1"), self.content)
        self.assertEqual(self.resolve(), (None, ""))
        self.check.assert_not_called()

    def test_launch_is_independent(self):
        path, _ = self.resolve()
        with patch.object(u.subprocess, "Popen") as start:
            u.launch(path, "")
            self.assertEqual(start.call_args.args[0], [str(path), "--from-updater"])
            self.assertEqual(
                start.call_args.kwargs["env"]["PYINSTALLER_RESET_ENVIRONMENT"], "1"
            )
            path.write_bytes(b"edited")
            with self.assertRaises(ValueError):
                u.launch(path, "")
            start.assert_called_once()


if __name__ == "__main__":
    unittest.main()
