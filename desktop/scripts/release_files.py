"""The desktop files of a GitHub release: all five installers, and their checksums.

    python desktop/scripts/release_files.py FOLDER [--tag v1.2.3]

FOLDER holds the installers as the desktop jobs named them. Every one of them has to be there, whole, and nothing else:
the README links each by name, so a release with one missing would hand out a dead link. Writes
FOLDER/SHA256SUMS-desktop.txt (`sha256sum -c` reads it). With --tag the tag has to be the version the installers were
built with. Standard library only."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path

INSTALLERS = ("babelscribe-setup.exe", "babelscribe-macos-arm64.dmg", "babelscribe-macos-x64.dmg",
              "babelscribe-linux-x64.AppImage", "babelscribe-linux-x64.deb")
SUMS = "SHA256SUMS-desktop.txt"
SMALLEST = 20_000_000      # each holds Python, ffmpeg and the window: 45 MB and more; far less means something broke
ROOT = Path(__file__).resolve().parents[2]


def versions(root: Path = ROOT) -> dict[str, str]:
    """What the package and the app say their version is."""
    package = re.search(r'__version__ = "([^"]+)"', (root / "babelscribe/__init__.py").read_text(encoding="utf-8"))
    app = json.loads((root / "desktop/src-tauri/tauri.conf.json").read_text(encoding="utf-8"))["version"]
    return {"babelscribe/__init__.py": package.group(1), "desktop/src-tauri/tauri.conf.json": app}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def prepare(folder: Path, tag: str | None = None, root: Path = ROOT) -> str:
    """Check the folder and write the checksum file; returns its text."""
    wrong = [f"{where} says {v}" for where, v in versions(root).items() if tag and tag != f"v{v}"]
    if wrong:
        raise SystemExit(f"the tag is {tag}, but {'; '.join(wrong)}: these installers must not go on that release")
    found = sorted(p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file() and p.name != SUMS)
    missing, extra = sorted(set(INSTALLERS) - set(found)), sorted(set(found) - set(INSTALLERS))
    if missing or extra:
        raise SystemExit(f"{folder}: missing {missing or 'nothing'}, not expected {extra or 'nothing'}")
    small = [f"{n} ({(folder / n).stat().st_size} bytes)" for n in INSTALLERS if (folder / n).stat().st_size < SMALLEST]
    if small:
        raise SystemExit(f"too small to be an installer: {', '.join(small)}")
    text = "".join(f"{sha256(folder / n)}  {n}\n" for n in INSTALLERS)
    (folder / SUMS).write_bytes(text.encode("ascii"))      # LF on every system, as sha256sum -c wants
    return text


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", type=Path)
    ap.add_argument("--tag", help="the tag being released")
    a = ap.parse_args(argv)
    print(prepare(a.folder, a.tag or None), end="")


if __name__ == "__main__":
    main()
