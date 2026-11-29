# babelscribe plugin

Turn audio and video files on your computer into subtitles (SRT, VTT) and plain text in any of Whisper's 99 languages,
using your own graphics card — AMD Radeon, NVIDIA, Intel Arc or Apple Silicon — or the CPU. Everything runs locally.

## Install

```
/plugin marketplace add phonology024/babelscribe
/plugin install babelscribe@babelscribe
```

The first line adds this repository as a marketplace (`.claude-plugin/marketplace.json` at its root); the second
installs the plugin from it. From a shell: `claude plugin marketplace add phonology024/babelscribe`, then
`claude plugin install babelscribe@babelscribe`.

## Use it
Ask Claude, for example: *"Make English subtitles for the newest video in my Downloads"*, *"Transcribe interview.mp3"*, or
*"ทำซับไทยให้คลิปล่าสุด แบบแม่นที่สุด"*. Claude finds the file, transcribes it on your GPU, writes `.srt` and `.txt` next to
it, and can then fix names, translate the subtitles or summarise them, or burn them into a copy of the video. Use accurate
mode for the fewest errors; it is much better for Thai and Hindi.

babelscribe also has a [desktop app](https://github.com/phonology024/babelscribe#download-the-app) for Windows, macOS and
Linux. The plugin does not need it.

Requires [uv](https://docs.astral.sh/uv/) (the MCP server starts with `uvx babelscribe==0.6.1 mcp`). Works in Claude Code
and in Cowork sessions on your computer; claude.ai chat cannot start local servers.

## What it runs, downloads and sends
- **Runs:** the `babelscribe` Python package (MIT) from PyPI, pinned to 0.6.1, as a local MCP server over stdio. It runs
  ffmpeg (bundled via imageio-ffmpeg) and whisper.cpp's `whisper-cli` on your machine.
- **Downloads on first use:** `whisper-cli` for your OS/GPU from https://github.com/phonology024/babelscribe/releases,
  Whisper models from https://huggingface.co/ggerganov/whisper.cpp, and in accurate mode the Thai or Hindi fine-tune
  (~1.7 GB, Apache-2.0) from https://github.com/phonology024/babelscribe/releases/tag/models-1. Cached in `~/.babelscribe`.
- **Sends:** no telemetry and no uploads. The transcript text is returned to Claude, in your conversation. When
  `translate_subtitles` (or `translate_to`) is used, the subtitle text also goes to the model server you run on this
  computer (Ollama, LM Studio, llama-server). It goes to another machine only if you set
  `BABELSCRIBE_LLM_ALLOW_REMOTE=1` yourself; Claude cannot switch that on.

## Tools
`transcribe` (writes subtitle/text files), `transcribe_folder` (every audio/video in a folder, one summary back),
`convert_subtitles` (re-wrap or re-export from the saved `.json`), `burn_subtitles` (the subtitles drawn onto a copy of a
video), `translate_subtitles` (with your local model server), `find_media` (lists media files in Downloads, Videos,
Desktop, Music, Documents), `list_devices`, `list_languages_and_models`.

## Privacy Policy
See https://phonology024.github.io/babelscribe/privacy.html — no data collection, no third-party sharing, local storage
only, contact via https://github.com/phonology024/babelscribe/issues.

## Licence
MIT. Built on whisper.cpp and OpenAI Whisper; fine-tunes belong to their authors.
