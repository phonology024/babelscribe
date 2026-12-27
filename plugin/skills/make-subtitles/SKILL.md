---
name: make-subtitles
description: Make subtitles or a transcript from an audio or video file on the user's computer. Use when the user asks to transcribe, caption or subtitle a video, recording, podcast, interview or voice note, wants an .srt/.vtt file, or asks what was said in a local media file.
---

Use the babelscribe tools; everything runs on the user's own computer and GPU.

1. **Find the file.** If the user gave a full path, use it. Otherwise call `find_media` (optionally with `name_contains`
   or `folder`) and confirm which file they mean when more than one fits.
2. **Pick the mode.**
   - Default: `transcribe` with `language` = the spoken language's ISO code if the user said it (e.g. `th`, `en`, `ja`),
     otherwise `auto`.
   - Set `accurate: true` when the user wants the fewest mistakes, for subtitles they will publish, or whenever the
     language is Thai or Hindi — it is several times slower, and with the Thai or Hindi fine-tune it makes far fewer
     errors in those two. If the result has `accurate_note`, the fine-tune could not be used: tell the user what it says.
   - Set `speakers: true` for an interview, meeting, podcast or anything where who said it matters, and `speaker_count` when
     the user said how many people there are. Afterwards, put names in with `convert_subtitles` and `speaker_names` (in the
     order they first speak), but only names the user gave or that are said in the recording. The labels can be wrong
     where people talk at once.
   - `formats` defaults to `srt,txt,json`; add `vtt` for web players. The `json` holds the word timings: to fix names or re-wrap later, edit its text and call `convert_subtitles` instead of transcribing again.
3. **Tell the user what to expect** before a long run: the first use downloads the speech model (~1.6 GB), and the
   first accurate run in Thai or Hindi also that language's fine-tune (~1.7 GB), so it can take a while; after that, about 20x real time on a modern GPU (a 10-minute video in ~30 s), slower with `accurate`.
4. **Report back** the files written and the device used, and show a short excerpt — not the whole transcript.
5. **Offer the follow-ups this enables:** fix misspelled names or terms in the .srt (keep every timestamp line
   unchanged), translate the subtitles into another language as a new file, or summarise the content.
   For a translation with correct timing and line lengths, call `translate_subtitles` with the `.json` and the
   target language: it uses the LLM running on the user's own computer (Ollama, LM Studio, llama-server). If none
   is running, the error says so; then translate the text yourself, keeping every timestamp line unchanged.
6. **Captions on the video itself** (TikTok, Reels, Shorts, "burn in", "hardcode"): after `transcribe`, call
   `burn_subtitles` with the video and the `.json` it wrote. `style`: `plain`, `karaoke` (each word lights up) or
   `shorts` (big, a few words at a time; the one to use for vertical video). It writes `NAME.subbed.mp4` and leaves
   the original alone. Fix wrong words in the `.json` first: the burned text cannot be edited afterwards.

If the tools are missing, the user needs [uv](https://docs.astral.sh/uv/) installed (the plugin starts the server with
`uvx`). If `list_devices` shows only `cpu`, transcription still works, just slower.
