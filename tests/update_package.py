"""Install the signed release in a temporary cache as if starting one version behind.
Usage: python tests/update_package.py --dist [--open]  or  --github [--open].
"""

import io, json, sys, tempfile
from pathlib import Path
from unittest.mock import patch

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root))
import updates as u


def test(local, show):
    dist = root / "dist"
    meta = u.parse((dist / "update.json").read_bytes())
    version = meta["version"]
    assert version == u.VERSION
    prior = u.version(version)
    assert prior[-1] > 0
    installed = ".".join(map(str, (*prior[:2], prior[2] - 1)))

    def fixture(url, timeout):
        if url == u.API:
            return io.BytesIO(
                json.dumps(
                    [
                        {
                            "draft": False,
                            "prerelease": True,
                            "tag_name": "v" + version,
                            "assets": [
                                {"state": "uploaded", "name": name}
                                for name in (u.EXE, "update.json")
                            ],
                        }
                    ]
                ).encode()
            )
        base = f"https://github.com/{u.REPO}/releases/download/v{version}/"
        assert url in (base + u.EXE, base + "update.json")
        return (dist / url.split("/")[-1]).open("rb")

    with tempfile.TemporaryDirectory(dir=root / ".local") as tmp:
        folder = Path(tmp) / "Updates"

        def report(message):
            if "%" not in message or message.endswith(" 100%"):
                print(message, flush=True)

        with patch.object(u, "fetch", fixture if local else u.fetch):
            exe, notice = u.resolve(folder, installed, report)
        assert not notice and exe and u.matches(exe, meta), notice
        print("PASS signed package and live EXE self-test", flush=True)
        with patch.object(u, "fetch", side_effect=TimeoutError):
            assert u.resolve(folder, installed, report)[0] == exe
        print("PASS verified cache during outage", flush=True)
        if show:
            child = u.launch(exe, "")
            assert child.wait() == 0
            print("PASS updated GUI exited normally")


if __name__ == "__main__":
    if sys.argv[1:2] not in (["--dist"], ["--github"]):
        raise SystemExit("Use --dist or --github")
    test(sys.argv[1] == "--dist", "--open" in sys.argv)
