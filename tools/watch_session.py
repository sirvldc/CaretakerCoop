"""Observe UE4SS and seat statistics locally. Never open a gameplay mailbox."""

import argparse
from pathlib import Path
import datetime
import re
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("win64", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--hours", type=float, default=6)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    path = args.win64 / "ue4ss/UE4SS.log"
    seats = args.win64 / "ue4ss/Mods/CaretakerCoop/io"
    end = time.monotonic() + 3600 * args.hours
    cursor = 0
    first = b""
    buffered = b""
    checked = {}

    def append(name, msg):
        with (args.output / name).open("a", encoding="utf-8") as f:
            print(msg, file=f)

    while time.monotonic() < end and not (args.output / "stop").exists():
        stamp = datetime.datetime.now().isoformat(timespec="seconds")
        try:
            with path.open("rb") as f:
                header = f.read(40)
                if header != first or f.seek(0, 2) < cursor:
                    cursor = 0
                    buffered = b""
                    first = header
                    append("activity.log", stamp + " log opened")
                f.seek(cursor)
                chunk = f.read(1024 * 1024)
                cursor = f.tell()
            lines = (buffered + chunk).split(b"\n")
            buffered = lines.pop()[-4096:]
            for line in lines:
                if b"[CaretakerCoop]" in line or b"Event loop end" in line:
                    append(
                        "activity.log", line[:1300].decode("utf-8", "replace").rstrip()
                    )
        except OSError:
            pass
        for file in seats.glob("crew_*/crew.status"):
            try:
                changed = file.stat().st_mtime
                if time.time() - changed > 6 or checked.get(file) == changed:
                    continue
                rows = file.read_text("ascii").splitlines()
                for row in rows:
                    m = re.fullmatch(
                        r"([1-4])\|[^|]*\|(-?\d+)\|(-?\d+)\|(\d+)\|(\d+)", row
                    )
                    if m:
                        append(
                            "metrics.csv",
                            ",".join([stamp, file.parent.name[-1], *m.groups()]),
                        )
                if rows:
                    checked[file] = changed
            except (OSError, UnicodeError):
                continue
        (args.output / "last-check.txt").write_text(stamp)
        time.sleep(1)


if __name__ == "__main__":
    main()
