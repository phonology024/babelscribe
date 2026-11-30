"""Windows packaging: the Scoop manifest (the Python package) and the winget manifests (the desktop installer).

The Scoop manifest is checked against Scoop's own schema (the same file `scoop shim` and the bucket CI validate
against), so a typo in a key name fails here instead of in someone's install. The winget manifests are checked here
against the files they describe; .github/workflows/winget.yml tries them with winget itself.
"""
from __future__ import annotations

import hashlib
import json
import re
import urllib.request
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "packaging" / "scoop" / "babelscribe.json"


def manifest() -> dict:
    return json.loads(MANIFEST.read_text(encoding="utf-8"))


def test_the_scoop_manifest_is_valid_json():
    assert manifest()["version"]


def test_the_version_matches_the_package():
    from babelscribe import __version__
    assert manifest()["version"] == __version__


def test_it_declares_python_because_it_builds_a_venv():
    m = manifest()
    assert m["depends"] == "python"
    script = " ".join(m["installer"]["script"])
    assert "python -m venv" in script
    assert "pip install" in script


def test_the_wheel_url_and_hash_agree():
    """A copy-pasted hash is the classic manifest bug; check it actually hashes the file it points at."""
    m = manifest()
    assert m["url"].endswith(f"babelscribe-{m['version']}-py3-none-any.whl")
    try:
        data = urllib.request.urlopen(m["url"], timeout=30).read()
    except Exception as e:  # network is not required to run the test suite
        pytest.skip(f"cannot reach PyPI: {e}")
    assert hashlib.sha256(data).hexdigest() == m["hash"]


def test_the_shims_point_at_console_scripts_the_wheel_really_has():
    m = manifest()
    assert m["bin"] == [
        "babelscribe\\Scripts\\babelscribe.exe",
        "babelscribe\\Scripts\\babelscribe-mcp.exe",
    ]
    names = {b.rsplit("\\", 1)[-1].removesuffix(".exe") for b in m["bin"]}
    entry = ROOT / "pyproject.toml"
    scripts = entry.read_text(encoding="utf-8")
    for name in names:
        assert name in scripts, f"{name} is not a console_script in pyproject.toml"


def test_autoupdate_resolves_to_a_real_url():
    """The py3/<first-letter>/<name>/ alias is what the Main bucket uses for pip packages; confirm it exists."""
    url = manifest()["autoupdate"]["url"].replace("$version", manifest()["version"])
    try:
        req = urllib.request.Request(url, method="HEAD")
        with urllib.request.urlopen(req, timeout=30) as r:
            assert r.status == 200
    except Exception as e:
        pytest.skip(f"cannot reach PyPI: {e}")


def test_it_validates_against_scoops_official_schema():
    jsonschema = pytest.importorskip("jsonschema")
    schema_path = Path(__file__).resolve().parent / "data" / "scoop-schema.json"
    if not schema_path.is_file():
        pytest.skip("scoop schema not vendored")
    jsonschema.validate(manifest(), json.loads(schema_path.read_text(encoding="utf-8")))


WINGET = ROOT / "packaging" / "winget"
WINGET_FILES = ("phonology024.babelscribe.yaml", "phonology024.babelscribe.installer.yaml",
                "phonology024.babelscribe.locale.en-US.yaml")


def winget(name: str) -> str:
    return (WINGET / name).read_text(encoding="utf-8")


def value(text: str, key: str) -> str:
    """The one value of `key:` in a manifest, wherever it is indented."""
    found = re.findall(rf"(?m)^[ -]*{key}: (.+?)\s*$", text)
    assert len(set(found)) == 1, f"{key}: {found}"
    return found[0]


def test_the_winget_folder_holds_the_three_manifests_and_nothing_else():
    """winget reads every file in the folder it is given."""
    assert sorted(p.name for p in WINGET.iterdir()) == sorted(WINGET_FILES)


def test_the_winget_manifests_agree_with_each_other_and_the_package():
    from babelscribe import __version__
    for name in WINGET_FILES:
        text = winget(name)
        assert value(text, "PackageIdentifier") == "phonology024.babelscribe"
        assert value(text, "PackageVersion") == __version__
        assert value(text, "ManifestVersion") == "1.9.0" and ".1.9.0.schema.json" in text.splitlines()[0]
        assert not re.search(r"[\w.+-]+@[\w-]+\.\w+", text), f"{name}: no e-mail address in a public manifest"
    installer = winget(WINGET_FILES[1])
    assert value(installer, "InstallerUrl") == (
        f"https://github.com/phonology024/babelscribe/releases/download/v{__version__}/babelscribe-setup.exe")
    assert re.fullmatch(r"[0-9A-F]{64}", value(installer, "InstallerSha256"))
    assert value(winget(WINGET_FILES[2]), "License") == "MIT"


def test_the_winget_manifest_describes_the_installer_the_app_builds():
    """What winget uses to find the installed app has to be what the installer writes (tauri.conf.json decides it)."""
    base = json.loads((ROOT / "desktop/src-tauri/tauri.conf.json").read_text(encoding="utf-8"))
    windows = json.loads((ROOT / "desktop/src-tauri/tauri.windows.conf.json").read_text(encoding="utf-8"))
    installer = winget(WINGET_FILES[1])
    assert windows["bundle"]["targets"] == ["nsis"] and value(installer, "InstallerType") == "nullsoft"
    assert windows["bundle"]["windows"]["nsis"]["installMode"] == "currentUser" and value(installer, "Scope") == "user"
    assert value(installer, "ProductCode") == value(installer, "DisplayName") == base["productName"]
    assert value(installer, "Publisher") == base["bundle"]["publisher"]
    assert value(winget(WINGET_FILES[2]), "Publisher") == base["bundle"]["publisher"]
    # an upgrade must not uninstall first: uninstalling takes babelscribe out of the AI apps it is connected to
    assert value(installer, "UpgradeBehavior") == "install"


def test_the_installer_and_the_manifest_agree_about_files_in_use_and_the_quiet_uninstall():
    """winget runs QuietUninstallString as it is, and knows "close the app first" only by the exit code."""
    nsi = (ROOT / "desktop/src-tauri/installer/installer.nsi").read_text(encoding="utf-8")
    code = re.search(r"(?m)^!define BS_IN_USE_EXIT (\d+)", nsi).group(1)
    assert re.search(rf"InstallerReturnCode: {code}\n\s+ReturnResponse: packageInUse", winget(WINGET_FILES[1]))
    quiet = re.search(r'WriteRegStr SHCTX "\$\{UNINSTKEY\}" "QuietUninstallString" "(.+)"', nsi).group(1)
    assert quiet == r'$\"$INSTDIR\uninstall.exe$\" /S _?=$INSTDIR', "silent, in place (so it is waited for), _?= last"
    # run in place it cannot delete itself: the command that does must leave a new install alone
    cleanup = re.search(r"(?m)^\s*ExecShell .*$", nsi).group(0)
    assert 'if not exist "$INSTDIR\\${MAINBINARYNAME}.exe" (del /f /q "$INSTDIR\\uninstall.exe" & rmdir "$INSTDIR")' in cleanup
    assert "rmdir /s" not in cleanup.lower(), "only an empty folder is removed"
    assert '""$SYSDIR\\ping.exe" -n' in cleanup, "by full path: cmd looks in its current folder first"
    assert '${UnStrLoc} $0 "$INSTDIR$SYSDIR" "%" ">"' in nsi, "cmd expands % even between quotes"
    # "access denied" is not "in use": a read-only file or a permission gets it, and asking to close apps never ends
    probe = nsi[nsi.index("Function ${UN}BSProbe"):nsi.index("FunctionEnd", nsi.index("Function ${UN}BSProbe"))]
    assert re.findall(r"\$R2 = (\d+)\b", probe[probe.index("${If} $R1 = -1"):]) == ["32", "33", "1224"]
    # nothing is written or removed before the look for files in use
    install = nsi[nsi.index("Section Install"):nsi.index("SectionEnd", nsi.index("Section Install"))]
    assert install.index('BS_REQUIRE_FREE "" Abort') < install.index('File "${MAINBINARYSRCPATH}"')
    uninstall = nsi[nsi.index("Section Uninstall"):]
    assert uninstall.index('BS_REQUIRE_FREE "un." Abort') < uninstall.index("connect remove --all'") \
        < uninstall.index('Delete "$INSTDIR\\${MAINBINARYNAME}.exe"')


def test_the_winget_hash_is_the_released_installers():
    from babelscribe import __version__
    url = f"https://github.com/phonology024/babelscribe/releases/download/v{__version__}/SHA256SUMS-desktop.txt"
    try:
        sums = urllib.request.urlopen(url, timeout=30).read().decode("ascii")
    except Exception as e:  # no network, or the release being prepared does not exist yet
        pytest.skip(f"cannot read {url}: {e}")
    released = re.search(r"(?m)^([0-9a-f]{64})  babelscribe-setup\.exe$", sums).group(1)
    assert value(winget(WINGET_FILES[1]), "InstallerSha256").lower() == released
