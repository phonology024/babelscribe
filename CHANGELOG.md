# Changelog

What changed in each release, newest first. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [semantic versioning](https://semver.org) as described in [API_STABILITY.md](API_STABILITY.md).
A change is written under **Unreleased** in the same pull request that makes it; `tools/release.py X.Y.Z` turns that
section into the release's section.

## [Unreleased]

## [0.7.0] - 2026-12-28

### Added
- Speaker labels: `--speakers` writes who spoke when, `Speaker 1:`, `Speaker 2:` ..., in every format, on every system,
  with nothing extra to install (about 65 MB downloaded the first time). If two to four people speak, say how many
  (`--speakers 2`): fewer mistakes. `babelscribe convert talk.json --speaker-names "Anna,Ben"` puts names in. In MCP:
  `speakers`, `speaker_count` and `speaker_names`; in the desktop app: *Label the speakers* and *Who is who* (#51). How
  often the labels are right: `docs/speaker-diarization.md`.
- Linux on arm64 (Raspberry Pi 5, ARM servers): babelscribe now downloads the prebuilt `whisper-cli` (CPU) by
  itself, and the Docker image is also built for `linux/arm64` (#56).
- A Vulkan variant of the Docker image (`:vulkan`, linux/amd64) for AMD and Intel GPUs on Linux, published with the
  version tags. Nobody has run it on a real card yet (#12).
- A conda-forge recipe in `packaging/conda-forge` (not submitted; babelscribe is not on conda-forge), built and
  tried in CI (#22).

### Fixed
- Windows: nothing could be transcribed when the user name (or `BABELSCRIBE_HOME`, or the temporary folder) had letters
  whisper-cli cannot read in a path, such as a name in Thai or Chinese. It now gets those files under a plain name.
- Translating with a model on this computer: when a proxy was set (`HTTP_PROXY`, or Windows' proxy settings), the
  subtitle text could go through the proxy. It now goes straight to the model server, and a local server that redirects
  to another machine is refused.
- `burn`, when it failed, deleted a file that was already there under the output's name. The video is now written under
  another name and only replaces that file when it is finished, and an output that is not a video file is refused.
- The Vulkan variant of the Docker image had no GPU driver inside, so it could not use a card passed to it. It now
  holds Mesa's drivers.

## [0.6.2] - 2026-12-27

### Added
- winget manifests for the Windows desktop app in `packaging/winget`. `tools/release.py` keeps their version and
  installer hash current.

### Fixed
- Windows desktop app: a long recording stopped for ever at "transcribing with ...", before whisper-cli started. ffmpeg
  shared the app's standard input with the thread that waits for the app to close, and its read never returned. No
  program babelscribe starts gets babelscribe's own standard input any more (#98, reported and diagnosed by @leochenliu).
- Windows installer: updating while an AI app was running `babelscribe-mcp.exe` reported success and left the old file in
  place. The installer and uninstaller now change nothing while a file is in use: they ask you to quit the AI app (Retry
  or Cancel), or, run silently, end with exit code 32. The app is not closed for you. An update that fails part way puts
  the old version back.
- Windows installer: updating left files of the old version's libraries next to the new ones. The app's library and
  licence folders are now replaced as a whole.
- Windows installer: it now registers a silent uninstall command, which `winget uninstall` runs; without one winget
  reported success while the uninstall window was still waiting.
- The Claude Desktop bundle and the plugin's README listed five of the eight tools. The plugin's README now also says
  that translating sends the subtitle text to the model server on your computer.

### Changed
- The descriptions in the MCP Registry entry, the Claude Desktop bundle and the Claude Code plugin mention the desktop
  app and accurate mode's Thai and Hindi models.

## [0.6.1] - 2026-11-29

The Thai and Hindi models of accurate mode now work everywhere, the desktop app included, with nothing extra to install.
The first accurate run in either language downloads that model (1.7 GB).

### Changed
- `--accurate` for Thai and Hindi no longer needs the one-time conversion: the fine-tune is downloaded ready to use
  (1.7 GB, once) from the `models-1` pre-release, continues where it stopped, and is installed only if it matches its
  pinned SHA-256. This also works in the desktop app, the standalone Windows build and the Claude Desktop bundle, which
  until now used large-v3. The same applies to `--text-model thai-pathumma`, `thai-thonburian` and `hindi-vasista`,
  with or without `babelscribe[finetune]` installed. A model converted earlier is used as it is. Authors, changes and
  licence (Apache-2.0): `docs/model-notices.md`.
- When that download cannot happen, accurate mode uses large-v3 and says why, if large-v3 is already on the computer or
  the file is gone from the server; otherwise it stops and says how to continue. A wrong checksum always stops.
- A fine-tune is downloaded before the first transcription pass, not after it.
- The desktop app says under *Accurate mode* what is still to be downloaded. `babelscribe models --json` has
  `accurate_download` for this, in place of `accurate_note`.

### Fixed
- The desktop app's *Stop* message said nothing half-done was kept; a stopped model download is kept, and continues.

## [0.6.0] - 2026-11-28

The desktop app: subtitles without a terminal, on Windows, macOS and Linux. Download it from the
[release page](https://github.com/phonology024/babelscribe/releases/latest). It is not code-signed, so the system warns
the first time (Windows: *More info*, then *Run anyway*; macOS: *Open Anyway* under Privacy & Security).

### Added
- The desktop installers are attached to the GitHub release: `babelscribe-setup.exe`, `babelscribe-macos-arm64.dmg`,
  `babelscribe-macos-x64.dmg`, `babelscribe-linux-x64.AppImage` and `babelscribe-linux-x64.deb`, with their checksums in
  `SHA256SUMS-desktop.txt`.
- Downloads of `whisper-cli` and the models continue where they stopped (a dropped connection, Ctrl+C, *Cancel*), and
  every model is now checked against a pinned sha256 before it is used.
- *Connect* also sets up OpenCode (version 2 or newer), with its own `opencode mcp add --global`; *Remove* takes out
  only babelscribe's entry from OpenCode's settings.
- Translation also finds colibri (port 8000).
- "If something goes wrong" in the README, `docs/troubleshooting.md`, and `docs/AI_SETUP.md`: setup steps an AI coding
  assistant can follow.
- `--progress-json`: progress, log lines and the result as one JSON object per line on stdout, for programs
  that drive the command line, such as the desktop app (`desktop/`, Windows, first version; see `docs/desktop-app.md`).
- The desktop app (`desktop/`) also builds for macOS (a `.dmg` for Apple Silicon and one for Intel, ad-hoc signed) and
  Linux (an `.AppImage` and a `.deb`), and stopping it ends whisper-cli and ffmpeg there too (`docs/desktop-app.md`).
- `--exit-when-stdin-closes`: for a program that keeps babelscribe's standard input open; when that program ends in any
  way, babelscribe stops whisper-cli and ffmpeg and exits. The desktop app uses it, so killing the app (or a crash) leaves
  nothing running on the GPU.
- Linux without the Vulkan library (`libvulkan1`, e.g. an AppImage on a minimal install): babelscribe says so once and
  downloads the CPU build of whisper-cli instead of failing with "error while loading shared libraries". A cached CPU
  build no longer outranks the Vulkan build once the library is installed, and a cached build of the flavour named with
  `--flavor` is preferred.
- Intel Macs: `babelscribe` downloads the CPU build of whisper-cli (`whisper-cli-macos-x64-cpu`, from release v0.5.0, with
  a pinned checksum) instead of failing with "no prebuilt whisper-cli". Every other platform keeps the v0.4.0 builds.
- `babelscribe connect add|remove|show|status APP` (`--json`): put babelscribe into Claude Desktop, Claude Code, Codex CLI,
  Cursor or Gemini CLI as an MCP server, or take it out again. A settings file is merged, never replaced; the old file is
  kept as `NAME.bak`; a file with a syntax error is refused and left as it is. The desktop app uses it
  (`docs/desktop-app.md`), and now ships `babelscribe-mcp` for it.
- `babelscribe connect remove --all`: takes babelscribe out of every app that has it set up with this program (the Windows
  uninstaller runs it, so no AI app keeps pointing at a program that is gone).
- `babelscribe llms [--json]`: which local models answer on the usual ports (for the desktop app's list of translators).
- `--burn-translated` (with `--burn` and `--translate-to`): draw the translated subtitles, into `NAME.LANG.subbed.mp4`.
- `--progress-json` also reports the progress of the translation (`"stage": "translate"`).
- Desktop app: translate the subtitles and burn them into the video (Plain, Karaoke or Shorts) from the Options screen,
  progress per step, a tab for the translated lines on the result screen, and a *Connect to an AI app* window.
- Free memory (RAM) is looked at before a model is downloaded (Windows, Linux including container limits, macOS; no new
  dependency). With no `-m` and not enough free memory for the default model (turbo), the largest model that fits is used
  and one line says which and why; `-m turbo` keeps it. A model you named (`-m`, `--text-model`, `--accurate`,
  `--translate`) is never changed, only warned about. If the memory cannot be found out, nothing changes. `babelscribe
  models` shows what each model needs, and `babelscribe models --json` (used by the desktop app) says what fits and why not.
  The peak memory of every model is measured and listed in `docs/memory.md`.

### Changed
- `--accurate` for Thai or Hindi, where the fine-tune cannot be had (the desktop app, the `.mcpb`, an install without the
  `[finetune]` extra, and no model converted earlier), uses large-v3 and says so, instead of failing.
- Fine-tunes come from one fixed commit of each repository, and only the files that are read are downloaded (6 GB less
  for Hindi and for Vietnamese). The converter and the one file it reads from openai/whisper are pinned and checked;
  `git` is no longer needed.
- Windows without the Vulkan library (a virtual machine, the basic display driver, some servers) gets the CPU build of
  whisper-cli, as Linux does. The GPU build is fetched by itself once the library is there.

### Fixed
- Converting a fine-tune on Linux or macOS ended in `PermissionError: whisper-quantize`.
- With `--accurate` (hybrid mode), words that the two models spelled differently at the start or end of a stretch of
  speech came out twice. On 50 FLEURS clips each: Thai CER 10.97% to 9.29%, Hindi WER 14.58% to 12.02% (CPU).
- An interrupted download, unpacking or model conversion could leave a half-made file that was used from then on.
- `--flavor cpu` ran the cached Vulkan build; and once a CPU build was cached, it was used even without the flag.
- `babelscribe llms` and translation no longer crash when something else answers on one of the ports tried.
- A download that failed github.com's certificate check on some Windows computers is retried with the system's trusted
  roots, with the check still on.

### Documentation
- The accuracy figures are measured with the `babelscribe` command itself, with the setup and the way to repeat them.
- Shorter README. Full usage, benchmarks, FAQ, languages and the privacy policy moved to `docs/usage.md`,
  `docs/benchmarks.md`, `docs/faq.md`, `docs/languages.md` and `docs/privacy.md`.

## [0.5.0] - 2026-11-22

### Added
- Several files or a whole folder in one command: `babelscribe a.mp4 b.mp3 talks/`, with `-r` for sub-folders and
  `--skip-existing` to resume; `babelscribe.api.transcribe_many` in Python ([#61](https://github.com/phonology024/babelscribe/pull/61)).
- Real progress: MCP clients get a percentage instead of a spinner, and the CLI shows a progress bar
  (`--no-progress` to hide it) ([#64](https://github.com/phonology024/babelscribe/pull/64)).
- `babelscribe convert talk.json -f srt,vtt,ass`: write the subtitles again from the saved JSON, with corrected
  text, another line width or reading-speed rules (`--max-cps`, `--min-duration`, `--max-duration`), without
  transcribing again. MCP tool `convert_subtitles` ([#66](https://github.com/phonology024/babelscribe/pull/66)).
- `--burn` and `babelscribe burn`: the video with the subtitles drawn on it, in a `plain`, `karaoke` or `shorts`
  look, with a font that has the letters of the language and GPU encoding where available. MCP tool
  `burn_subtitles` ([#67](https://github.com/phonology024/babelscribe/pull/67)).
- `--translate-to LANG` and `babelscribe translate`: subtitles in any language through an LLM running on your own
  computer (llama-server, Ollama, LM Studio), timing kept. MCP tool `translate_subtitles` ([#70](https://github.com/phonology024/babelscribe/pull/70)).
- Standalone Windows build: `babelscribe.exe`, no Python needed, attached to the GitHub release ([#69](https://github.com/phonology024/babelscribe/pull/69)).
- Homebrew formula in `HomebrewFormula` ([#42](https://github.com/phonology024/babelscribe/pull/42)).
- README in Telugu ([#71](https://github.com/phonology024/babelscribe/pull/71)).
- MCP tool `transcribe_folder`: every audio/video file in a folder in one request, one summary back; a file that
  fails does not stop the rest ([#36](https://github.com/phonology024/babelscribe/pull/36)).
- Docker image (CPU by default, Vulkan as a build argument), built and tested in CI and pushed to GHCR on a version
  tag ([#40](https://github.com/phonology024/babelscribe/pull/40)).
- The Claude Code plugin can be installed from this repository's own marketplace
  ([#44](https://github.com/phonology024/babelscribe/pull/44)).
- `PKGBUILD` for the Arch User Repository in `packaging/aur` (not yet submitted)
  ([#41](https://github.com/phonology024/babelscribe/pull/41)).
- `CHANGELOG.md`, `RELEASING.md`, `tools/release.py` (one-command version bump and packaging hashes), and PyPI
  trusted publishing from the version tag ([#54](https://github.com/phonology024/babelscribe/issues/54)).
- CI: one real transcription per OS, and before a built binary is released ([#63](https://github.com/phonology024/babelscribe/pull/63)); `whisper-cli` builds for
  linux-arm64 and Intel macOS (the package starts using them in a later release) ([#68](https://github.com/phonology024/babelscribe/pull/68)); Python 3.9 tested on
  ubuntu-24.04 ([#72](https://github.com/phonology024/babelscribe/pull/72)).

### Changed
- The MCP tools write a `.json` next to the subtitles by default, so `convert`, `burn` and `translate` can use it
  later ([#66](https://github.com/phonology024/babelscribe/pull/66)).
- The downloaded `whisper-cli` is checked against a pinned SHA-256 and comes from a pinned release ([#62](https://github.com/phonology024/babelscribe/pull/62)).

### Fixed
- Linux arm64 and Intel macOS asked for a prebuilt `whisper-cli` that was never built and got a bare "HTTP Error 404".
  They now get the list of builds that exist and how to build one
  ([#39](https://github.com/phonology024/babelscribe/pull/39)).

### Documentation
- Speaker diarization: the options and their measured cost ([#45](https://github.com/phonology024/babelscribe/pull/45)).

## [0.4.0] - 2026-11-05

### Added
- `babelscribe doctor`: checks your setup and reports what is missing.
- `--prompt "names, terms"`: custom vocabulary (`vocabulary` in the MCP `transcribe` tool).
- `--translate`: translates speech to English (`translate` in MCP).
- `--max-line-chars`: subtitle line wrapping, with a smaller default for Thai and CJK.
- `-f ass`: karaoke subtitles that highlight each word as it is spoken.
- `vietnamese-toantam` for `--text-model`. It has no FLEURS benchmark yet, so `--accurate` does not use it.
- `API_STABILITY.md`, and a Scoop manifest in `packaging/scoop` (not yet submitted to a bucket).
- CI on Python 3.9 to 3.13 on Windows, Linux and macOS.

### Fixed
- Names with dots keep them, so `meeting.v1.mp4` and `meeting.v2.mp4` no longer overwrite each other's subtitles.
- `-o` creates its output folder before the slow work starts.
- An unknown or non-numeric `--device` fails straight away and lists the devices that exist.

### Changed
- `-o` is a base path and the extension is always appended: `-o x.srt` writes `x.srt.srt`. Use `-o x`.

## [0.3.2] - 2026-10-06

### Added
- MCP server (`babelscribe mcp`): transcribe from any AI app that supports local MCP servers.
- Claude Desktop extension (`babelscribe.mcpb`) and a Claude Code plugin.
- Listing in the MCP Registry, published from CI on each version tag.
- Privacy policy and a contributor guide.

### Fixed
- The device probe no longer passes `-np`, so static builds still list their GPUs.

## [0.2.1] - 2026-10-06

### Fixed
- Prebuilt x64 binaries are portable (AVX2 baseline) instead of built for the CI machine's CPU.
- A cached `whisper-cli` that crashes with "illegal instruction" is deleted and downloaded again.

## [0.2.0] - 2026-10-06

### Added
- `--accurate`: large-v3 with beam search, or the best fine-tune for the language.
- Benchmarks: 16 languages on FLEURS, and four TED / TEDx talks scored against human captions.

## [0.1.1] - 2026-10-06

### Changed
- Linux CUDA binaries are built in the NVIDIA container. Windows CUDA is dropped: the Vulkan build covers NVIDIA.
- A release publishes whichever binaries built, so one failing flavour does not block the others.

## [0.1.0] - 2026-10-06

### Added
- First release: any audio or video file to SRT / VTT / TXT / JSON in Whisper's 99 languages, on AMD, NVIDIA, Intel
  and Apple GPUs or the CPU, through prebuilt whisper.cpp binaries (Vulkan, CUDA, Metal).
- Hybrid mode: a language fine-tune for the text, `large-v3-turbo` for the timing.
