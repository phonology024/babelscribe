# Windows packaging

## Scoop — ready to submit

`scoop/babelscribe.json` installs babelscribe from the PyPI wheel into its own venv and shims both console scripts
(`babelscribe` and `babelscribe-mcp`). It follows the same pattern the official Main bucket uses for pip-installed
tools such as `git-machete`.

Validated against Scoop's own schema (`tests/data/scoop-schema.json`), and
`tests/test_windows_packaging.py` checks that the hash matches the wheel it points at and that the shims exist as
console scripts in `pyproject.toml`.

**To submit**, open a PR adding the file to a bucket. Two options:

- **`ScoopInstaller/Extras`** — the usual home for tools like this. The bucket has pip-based manifests already
  (`cookiecutter`, `cruft`), so the pattern is accepted.
- **A babelscribe bucket** — `scoop bucket add babelscribe https://github.com/phonology024/scoop-bucket` then
  `scoop install babelscribe/babelscribe`. Necessary if the Extras PR is declined; self-hosted buckets work fine.

Nothing in the repo needs to change for either route.

## winget — the desktop app

`winget/` holds the three manifests (schema 1.9, `phonology024.babelscribe`) for the Windows desktop app. They point at
`babelscribe-setup.exe` on the GitHub release of the same version. It is the desktop app that winget installs; the Python
package cannot be a winget package, because winget has no installer type that runs `pip install`.

| | |
|---|---|
| Installer | NSIS (Tauri's template, `desktop/src-tauri/installer/installer.nsi`); winget runs it with `/S` |
| Scope | this user only (`%LOCALAPPDATA%\babelscribe`), no administrator |
| Apps list entry | `HKCU\...\Uninstall\babelscribe`: name and publisher `babelscribe`; winget finds the app by it |
| Upgrade | `UpgradeBehavior: install`: the new setup runs over the old one, nothing is uninstalled first. The app's `_internal` and `licenses` folders are replaced as a whole, so no file of the old version stays in them |
| Files in use | nothing is changed while a program uses a file of the install, such as `babelscribe-mcp.exe` run by a connected AI app: silent exit code 32 (`ExpectedReturnCodes`: `packageInUse`), a Retry / Cancel box otherwise. The program is not ended. A copy that fails puts the old version back |
| Uninstall | winget runs the installer's `QuietUninstallString`: silent, and the program is gone when it returns, with its exit code. The uninstaller's own file and the empty folder follow a few seconds later; in a folder with a `%` in its path that file is left |
| Signing | none (see the README's note on SmartScreen) |

The last three rows hold for installers built from this `installer.nsi`. The 0.6.1 installer writes no
`QuietUninstallString` (`winget uninstall` reports success while its uninstall window is still waiting) and, run while
`babelscribe-mcp.exe` is running, reports success and leaves the old one in place.

`winget upgrade --uninstall-previous` is not the default: it asks winget to uninstall and then install, and that is what
happens. winget runs the same command as for `winget uninstall`, so the uninstaller takes babelscribe out of the AI apps
it was connected to; connect them again in the app.

`tools/release.py` keeps them current: the version bump rewrites the version and the two URLs, and `--after-pypi` writes
the installer's sha256 from the release's `SHA256SUMS-desktop.txt` (RELEASING.md, step 7). Keep only the three manifests
in `winget/`: winget reads every file in the folder it is given.

Check them with `winget validate --manifest packaging/winget`. Installing from local manifests needs an administrator to
allow it (`winget settings --enable LocalManifestFiles`), so the install, upgrade and uninstall tests run on a
throw-away GitHub runner, with `desktop/scripts/check_winget.ps1` (it refuses to run anywhere else):
- `.github/workflows/winget.yml`, for pull requests that touch these manifests or `desktop/`: the released installer;
- `desktop.yml`, for pull requests: the installer it has just built, after
  `desktop/scripts/check_installer_in_use.ps1`.

winget marks the installer of a **local** manifest as downloaded from the internet, and on the runner Microsoft
Defender SmartScreen then stopped this unsigned one ("Windows protected your PC"), so `winget install --manifest` waited
for an answer; the test turns that check off on the runner. For a source winget trusts it marks the installer as trusted
instead (winget's `DownloadFlow.cpp`, v1.11.510); that path cannot be tried before the package is in such a source.

## Standalone build (no Python) — built by CI

`standalone/` holds the recipe for `babelscribe-<version>-windows-x64.zip`: `babelscribe.exe` and
`babelscribe-mcp.exe` in one folder with Python and every library inside (PyInstaller, one-folder mode).
`.github/workflows/build-standalone.yml` builds it, tests it, and attaches it to the GitHub release when a version tag
is pushed.

| Measured on Windows 11 | |
|---|---|
| Folder size | 146 MB, of which 101 MB is ffmpeg (the same ffmpeg the pip install brings) |
| `babelscribe.exe --version` | 0.15 to 0.25 s |
| First run with an empty cache (downloads whisper-cli and the tiny model, transcribes an 11 s clip) | 5 s |

One-folder was chosen over one-file because a one-file executable unpacks all 146 MB to a temp folder on every start.
The python.org embeddable runtime plus wheels would be about the same size (ffmpeg dominates) and needs its own
launcher executables, so it was not pursued.

`standalone/smoke_test.py` is the test CI runs: it starts both programs with an environment that has no Python (no
`PATH` entry, no `PYTHON*` variables) and an empty babelscribe home, then checks `--version`, a real first-run
transcription, and an MCP handshake plus tool list over stdio.

Not included, on purpose:
- **Code signing.** The executables are unsigned, so SmartScreen shows "unknown publisher" the first time. A
  certificate costs money every year; that is the maintainer's decision.
- **The fine-tune converter**: it needs torch and transformers (about 2.5 GB). `--accurate` for Thai and Hindi, and
  `--text-model` with those fine-tunes, work without it (the files are downloaded ready to use). Only `--text-model
  vietnamese-toantam` stops with the usual "needs extras" message; use the pip install for it.

## Testing note

The Scoop manifest was written on a machine with no Windows. What *was* verified:

- Scoop manifest valid against the official schema ✅
- Sha256 matches the live PyPI wheel ✅
- Shims match the console scripts in `pyproject.toml` ✅
- Autoupdate URL pattern resolves (HTTP 200) ✅

What is **not** verified: an actual `scoop install` on Windows. Someone on Windows 11 should run it before the bucket
PR is opened.