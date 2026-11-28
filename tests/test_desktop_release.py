"""The desktop installers on a release: all five or none, with checksums, built as the version being tagged, and the
names the README links to."""
import hashlib
import importlib.util
import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("release_files", ROOT / "desktop" / "scripts" / "release_files.py")
rf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rf)

WORKFLOW = (ROOT / ".github/workflows/desktop.yml").read_text(encoding="utf-8")
LATEST = "https://github.com/phonology024/babelscribe/releases/latest/download/"


@pytest.fixture
def folder(tmp_path, monkeypatch):
    monkeypatch.setattr(rf, "SMALLEST", 10)
    out = tmp_path / "files"
    out.mkdir()
    for i, name in enumerate(rf.INSTALLERS):
        (out / name).write_bytes(bytes([i]) * 100)
    return out


def test_all_five_get_a_checksum_file_that_sha256sum_reads(folder):
    text = rf.prepare(folder)
    assert (folder / rf.SUMS).read_bytes() == text.encode() and b"\r" not in (folder / rf.SUMS).read_bytes()
    lines = text.splitlines()
    assert [line.split("  ")[1] for line in lines] == list(rf.INSTALLERS)
    for line in lines:
        digest, name = line.split("  ")
        assert digest == hashlib.sha256((folder / name).read_bytes()).hexdigest()
    assert rf.prepare(folder) == text, "a second run does not count its own file"


@pytest.mark.parametrize("damage,said", [
    (lambda f: (f / "babelscribe-macos-x64.dmg").unlink(), "missing.*babelscribe-macos-x64.dmg"),
    (lambda f: (f / "launch.png").write_bytes(b"x" * 100), "not expected.*launch.png"),
    (lambda f: (f / "babelscribe-setup.exe").write_bytes(b""), "too small.*babelscribe-setup.exe"),
], ids=["one-missing", "something-else", "empty-file"])
def test_anything_less_than_five_whole_installers_stops_the_release(folder, damage, said):
    damage(folder)
    with pytest.raises(SystemExit, match=said):
        rf.prepare(folder)
    assert not (folder / rf.SUMS).exists()


def test_the_tag_has_to_be_the_version_the_app_was_built_with(folder, tmp_path):
    from babelscribe import __version__
    assert set(rf.versions().values()) == {__version__}
    assert rf.prepare(folder, f"v{__version__}")
    for tag in ("v0.0.1", __version__, f"v{__version__}-rc1"):
        with pytest.raises(SystemExit, match="must not go on that release"):
            rf.prepare(folder, tag)


def test_the_names_are_the_ones_the_jobs_build():
    for name in rf.INSTALLERS:
        pattern = re.sub(r"macos-(arm64|x64)", r"macos-${{ matrix.name }}", name)
        assert f"out/{pattern}" in WORKFLOW, name


@pytest.mark.parametrize("page", ["README.md", "docs/index.html"])
def test_the_download_links_are_exactly_the_files_a_release_gets(page):
    text = (ROOT / page).read_text(encoding="utf-8")
    linked = set(re.findall(re.escape(LATEST) + r"([A-Za-z0-9._-]+)", text)) - {"babelscribe.mcpb"}   # build-binaries.yml
    assert linked == {*rf.INSTALLERS, rf.SUMS}


def test_only_a_tag_publishes_after_all_builds_and_the_two_release_jobs_take_turns():
    yaml = pytest.importorskip("yaml")
    desktop = yaml.safe_load(WORKFLOW)
    on = desktop.get("on", desktop.get(True))
    assert on["push"]["tags"] == ["v*"]
    jobs = desktop["jobs"]
    assert sorted(jobs["release-files"]["needs"]) == ["linux", "macos", "windows"] and "if" not in jobs["release-files"]
    release = jobs["release"]
    assert release["needs"] == "release-files" and release["if"] == "startsWith(github.ref, 'refs/tags/v')"
    assert desktop["permissions"] == {"contents": "read"} and release["permissions"] == {"contents": "write"}
    binaries = yaml.safe_load((ROOT / ".github/workflows/build-binaries.yml").read_text(encoding="utf-8"))["jobs"]["release"]
    assert release["concurrency"] == binaries["concurrency"] and release["concurrency"]["cancel-in-progress"] is False
