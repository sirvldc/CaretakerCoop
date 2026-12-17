"""Build a portable Windows distribution with the matching source and notices."""

import argparse, hashlib, os, shutil, subprocess, sys, tomllib, zipfile
from pathlib import Path
from importlib.metadata import distribution

root = Path(__file__).resolve().parents[1]
os.chdir(root)
sys.path.insert(0, str(root))
import launcher


def run(*args):
    subprocess.run(args, check=True)


def copy(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dst)


def notices(dst):
    cargo = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo")) / "registry/src"
    for dep in tomllib.loads(Path("Cargo.lock").read_text())["package"]:
        if not dep.get("source"):
            continue
        name = dep["name"] + "-" + dep["version"]
        found = list(cargo.glob("*/" + name + "/LICENSE*"))
        if not found:
            raise FileNotFoundError(name)
        for f in found:
            if f.is_file():
                copy(f, dst / name / f.name)
    base = Path(sys.base_prefix)
    copy(base / "LICENSE.txt", dst / "Python.txt")
    for f in (base / "tcl").glob("*/license.terms"):
        copy(f, dst / (f.parent.name + ".txt"))
    package = distribution("pyinstaller")
    for f in package.files:
        if "dist-info/licenses" in str(f) and f.locate().is_file():
            copy(f.locate(), dst / "PyInstaller" / f.name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--sign-update",
        action="store_true",
        help="Official release only. Enable updates and sign the EXE metadata.",
    )
    parser.add_argument(
        "--public-player",
        action="store_true",
        help="Include the dedicated distribution player client from the ignored build directory",
    )
    parser.add_argument(
        "--assemble",
        action="store_true",
        help="Reuse the launcher already built in dist",
    )
    parser.add_argument(
        "--bridge", type=Path, default=Path("target/release/caretaker-coop.exe")
    )
    args = parser.parse_args()
    if args.sign_update and not args.public_player:
        raise ValueError("Signed updates require a public distribution build")
    if args.public_player and args.assemble:
        raise ValueError("Build public packages from scratch")
    build = Path(".local/pack")
    build.mkdir(parents=True, exist_ok=True)
    out = Path("dist/CaretakerCoop")
    if not args.assemble:
        # Omit local account paths from Rust panic locations in distributed binaries.
        if "RUSTFLAGS" not in os.environ:
            os.environ.setdefault(
                "CARGO_ENCODED_RUSTFLAGS",
                f"--remap-path-prefix={root}=project\x1f--remap-path-prefix={Path.home()}=home",
            )
        run("cargo", "build", "--locked", "--release")
        if out.exists():
            import time

            out.rename(build / ("previous-" + str(time.time_ns())))
        run(
            sys.executable,
            "-m",
            "PyInstaller",
            "--onedir",
            "--windowed",
            "--noupx",
            "--name",
            "CaretakerCoop",
            "--workpath",
            str(build / "work"),
            "--specpath",
            str(build / "spec"),
            "--distpath",
            "dist",
            "--log-level",
            "WARN",
            "launcher.py",
        )
    copy(args.bridge, out / "caretaker-coop.exe")
    copy(launcher.package(), out / "ue.zip")
    if args.public_player:
        import epic_sdk, json

        if epic_sdk.bundled().exists():
            raise ValueError("Remove the local player.cfg before building a release")
        values = epic_sdk.settings(root / ".local/dist-client/client.dat")
        (out / "player.cfg").write_text(
            json.dumps(dict(zip(epic_sdk.FIELDS, [s.decode() for s in values]))),
            encoding="ascii",
        )
    elif (out / "player.cfg").exists():
        raise ValueError("Unexpected player configuration in output")
    if args.sign_update:
        if (
            tomllib.loads(Path("Cargo.toml").read_text())["package"]["version"]
            != launcher.updates.VERSION
        ):
            raise ValueError("Launcher and bridge version mismatch")
        (out / "signed-updates").write_text(launcher.updates.VERSION, encoding="ascii")
    elif (out / "signed-updates").exists():
        raise ValueError("Refusing to reuse a signed output directory")
    notices(out / "Notices")
    for f in ("README.md", "LICENSE", "THIRD_PARTY.md", "TESTING.md", "EPIC.md"):
        copy(Path(f), out / f)
    files = [
        Path(n)
        for n in (
            "launcher.py",
            "updates.py",
            "Cargo.toml",
            "epic_pipe.py",
            "epic_rooms.py",
            "epic_sdk.py",
            "epic_session.py",
            "Cargo.lock",
            "events.txt",
            ".gitignore",
            ".gitattributes",
            "README.md",
            "LICENSE",
            "THIRD_PARTY.md",
            "TESTING.md",
            "EPIC.md",
        )
    ]
    for name in ("src", "tools", "mod", "tests"):
        for p in Path(name).rglob("*"):
            if p.suffix in (".rs", ".py", ".lua", ".ps1"):
                files.append(p)
                if name == "mod":
                    copy(p, out / p)
    with zipfile.ZipFile(out / "source.zip", "w", zipfile.ZIP_DEFLATED) as z:
        for f in files:
            z.write(f)
    run(str(out / "CaretakerCoop.exe"), "--self-test")
    archive = Path("dist/CaretakerCoop-Windows-x64.zip")
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        for f in out.rglob("*"):
            if f.is_file():
                z.write(
                    f,
                    f.relative_to(out.parent),
                    compress_type=(
                        zipfile.ZIP_STORED
                        if f.suffix == ".zip"
                        else zipfile.ZIP_DEFLATED
                    ),
                )
    with zipfile.ZipFile(archive) as z:
        if z.testzip() is not None:
            raise ValueError("archive failed verification")
    checksum = launcher.digest(archive)
    archive.with_suffix(".sha256").write_text(checksum + "  " + archive.name + "\n")
    print(archive, archive.stat().st_size, checksum)
    # Include the upstream ZIP unmodified and distribute matching sources in
    # both formats. Keep the executable self-contained for offline installs.
    extras = []
    if args.sign_update:
        extras.extend(
            ["--add-data", str((out / "signed-updates").resolve()) + os.pathsep + "."]
        )
    if args.public_player:
        extras.extend(
            ["--add-data", str((out / "player.cfg").resolve()) + os.pathsep + "."]
        )
    for name in (
        "mod",
        "Notices",
        "ue.zip",
        "caretaker-coop.exe",
        "source.zip",
        "README.md",
        "TESTING.md",
        "EPIC.md",
        "LICENSE",
        "THIRD_PARTY.md",
    ):
        src = (out / name).resolve()
        extras.extend(
            ["--add-data", str(src) + os.pathsep + (name if src.is_dir() else ".")]
        )
    run(
        sys.executable,
        "-m",
        "PyInstaller",
        "--onefile",
        "--windowed",
        "--noupx",
        "--name",
        "CaretakerCoop-Windows-x64",
        "--workpath",
        str(build / "one"),
        "--specpath",
        str(build / "spec"),
        "--distpath",
        "dist",
        "--log-level",
        "WARN",
        *extras,
        "launcher.py",
    )
    exe = archive.with_suffix(".exe")
    run(str(exe), "--self-test")
    checksum_exe = launcher.digest(exe)
    (out.parent / "SHA256SUMS.txt").write_text(
        f"{checksum_exe}  {exe.name}\n{checksum}  {archive.name}\n", encoding="ascii"
    )
    print(exe, exe.stat().st_size, checksum_exe)
    if args.sign_update:
        import sign_update

        sign_update.release(out.parent)


if __name__ == "__main__":
    main()
