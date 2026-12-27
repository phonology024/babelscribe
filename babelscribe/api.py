"""One function the CLI and the MCP server share: media file in -> subtitle/transcript files out."""
from __future__ import annotations

import contextlib
import os
import subprocess
import time
from pathlib import Path
from typing import Callable

from . import __version__, backend, hybrid, models, ram, speakers as speaker_labels, transcribe, writers


MEDIA = {".mp4", ".mkv", ".mov", ".avi", ".webm", ".m4v", ".mp3", ".wav", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".wma"}


def collect_media(inputs: list[str | Path], recursive: bool = False) -> list[tuple[Path, Path]]:
    """Expand files and folders into [(media file, root)], sorted and without duplicates.

    A folder contributes every audio/video file in it (and in its sub-folders when recursive); root is that
    folder, so its sub-folders can be kept under an output folder. A file named directly is taken as is,
    whatever its extension, with its own folder as root."""
    seen: dict[Path, Path] = {}
    for item in inputs:
        p = Path(item).expanduser()
        if p.is_dir():
            found = p.rglob("*") if recursive else p.glob("*")
            # NAME.subbed.mp4 is what --burn writes: a second run on the folder must not subtitle it again
            for f in sorted(f for f in found if f.is_file() and f.suffix.lower() in MEDIA
                            and not f.stem.lower().endswith(".subbed")):
                seen.setdefault(f, p)
        elif p.is_file():
            seen.setdefault(p, p.parent)
        else:
            raise FileNotFoundError(f"no such file or folder: {p}")
    return list(seen.items())


def output_bases(media: list[tuple[Path, Path]], out_root: str | Path | None = None) -> dict[Path, Path]:
    """Where each file's subtitles go, as {media path: output path without extension}. Never two files on one path.

    Next to the media by default; under out_root with the same sub-folders when given, so b/talk.mp4 does not
    land on a/talk.mp4. talk.mp4 and talk.mp3 in one folder would both write talk.srt, so files whose base
    collides keep their full name instead: talk.mp4.srt and talk.mp3.srt."""
    out_root = Path(out_root).expanduser() if out_root else None

    def base(p: Path, root: Path, stem: str) -> Path:
        return (out_root / p.relative_to(root).parent if out_root else p.parent) / stem
    groups: dict[str, list[tuple[Path, Path]]] = {}
    for p, root in media:
        groups.setdefault(str(base(p, root, p.stem)).lower(), []).append((p, root))   # lower(): Windows and macOS ignore case
    return {p: base(p, root, p.stem if len(group) == 1 else p.name) for group in groups.values() for p, root in group}


def transcribe_many(
    inputs: list[str | Path],
    recursive: bool = False,
    out_dir: str | Path | None = None,
    skip_existing: bool = False,
    formats: list[str] | None = None,
    log: Callable[[str], None] = print,
    **options,
) -> dict:
    """Transcribe several files and/or folders, one file at a time. A file that fails is recorded and the rest
    still run. Returns {"total", "succeeded", "skipped", "failed", "files": [one entry per file]}.

    options are passed to transcribe_file (lang, model, accurate, prompt, device, ...)."""
    formats = formats or ["srt", "json"]
    media = collect_media(inputs, recursive)
    bases = output_bases(media, out_dir)
    results: list[dict] = []
    with shared_setup():
        for i, (src, _) in enumerate(media, 1):
            base = bases[src]
            if skip_existing and all((base.parent / f"{base.name}.{f}").exists() for f in formats):
                log(f"[{i}/{len(media)}] {src.name}: already done, skipped")
                results.append({"path": str(src), "ok": True, "skipped": True, "files": []})
                continue
            log(f"[{i}/{len(media)}] {src.name}")
            try:
                r = transcribe_file(src, formats=formats, out=base, log=log, **options)
            except (Exception, SystemExit) as e:   # SystemExit: how the CLI paths report a bad model or format
                why = f"{type(e).__name__}: {e}"
                if isinstance(e, subprocess.CalledProcessError):   # its str() is the whole command line
                    why = f"{Path(str(e.cmd[0])).stem} could not process this file (exit code {e.returncode})"
                log(f"  failed: {why}")
                results.append({"path": str(src), "ok": False, "error": why})
                continue
            results.append({"path": str(src), "ok": True, "skipped": False, "files": r["files"],
                            "language": r["lang"], "segments": r["segments"], "seconds": r["seconds"],
                            **{k: r[k] for k in ("accurate_note", "speakers", "speakers_note") if k in r}})
    failed = sum(not r["ok"] for r in results)
    skipped = sum(bool(r.get("skipped")) for r in results)
    return {"total": len(media), "succeeded": len(results) - failed - skipped, "skipped": skipped,
            "failed": failed, "files": results}


def _quantizer(binary: Path) -> Path:
    return binary.parent / ("whisper-quantize.exe" if binary.suffix == ".exe" else "whisper-quantize")


def _device_id(device: str | int, found: list[dict]) -> int:
    """Turn a user-supplied device into an id whisper.cpp actually reported.

    `--device foo` used to escape as a bare ValueError from int(), and an id that is not in the list (5, -1)
    was passed straight to whisper-cli. Both now fail here, before the run, with the ids that do exist."""
    try:
        dev = int(device)
    except (TypeError, ValueError):
        raise ValueError(f"device must be 'auto' or a GPU id, not {device!r}") from None
    ids = [d["id"] for d in found]
    if dev not in ids:
        listed = ", ".join(f"{i} ({d['backend']} {d['name']})" for i, d in zip(ids, found)) or "none"
        raise ValueError(f"no device {dev}; available: {listed}")
    return dev


_shared: dict | None = None   # setup() results kept for the length of one batch, see shared_setup()


@contextlib.contextmanager
def shared_setup():
    """Inside this block setup() runs once per (model, bin, flavor) instead of once per file.

    Listing the devices loads the model, which costs seconds; a folder of 200 short clips should pay that once.
    Nothing is kept after the block, so a later call sees a binary or GPU that changed in between."""
    global _shared
    outer, _shared = _shared, ({} if _shared is None else _shared)
    try:
        yield
    finally:
        _shared = outer


def setup(model: str = "turbo", bin: str | None = None, flavor: str | None = None) -> tuple[Path, Path, list[dict]]:
    """Find (or download) whisper-cli and the model, and list the devices it can use."""
    key = (model, bin, flavor)
    if _shared is not None and key in _shared:
        return _shared[key]
    binary = backend.find_binary(bin, flavor)
    timing = models.ensure(model, _quantizer(binary))
    binary, found = backend.probe_or_refetch(binary, timing, flavor)
    if _shared is not None:
        _shared[key] = (binary, timing, found)
    return binary, timing, found


# The model used when none is named. BABELSCRIBE_MODEL changes it for callers that cannot pass one: the MCP tools
# have no model argument, so this is how a small machine (or CI) makes an AI app use "small" or "tiny".
class _Unchosen(str):
    """"turbo" because nobody named a model: the one case where a computer with little free memory is given a smaller one."""


UNCHOSEN = _Unchosen("turbo")
DEFAULT_MODEL = os.environ.get("BABELSCRIBE_MODEL") or UNCHOSEN

_told: set[str] = set()      # memory lines already said in this process: a folder of 200 files says each once


def _tell(log: Callable[[str], None], line: str | None) -> None:
    if line and line not in _told:
        _told.add(line)
        log(line)


def _fine_tune(name: str, binary: Path) -> Path:
    """models.ensure for a text model. Inside shared_setup() a download that failed is not started again for the next
    file: offline, every file of a folder would otherwise wait through all the retries."""
    key = ("not downloaded", name)
    if _shared is not None and key in _shared:
        raise _shared[key]
    try:
        return models.ensure(name, _quantizer(binary))
    except models.NotDownloaded as e:
        if _shared is not None:
            _shared[key] = e
        raise


def _once(fn: Callable[[], bool]) -> Callable[[], bool]:
    box: list[bool] = []

    def get() -> bool:
        if not box:
            box.append(bool(fn()))
        return box[0]
    return get


def _memory(model: str, text_model: str | None, accurate: bool, translate: bool, log: Callable[[str], None],
            src: str | Path | None = None, bin: str | None = None, flavor: str | None = None):
    """Look at the free memory before anything is downloaded. Returns (model to use, memory info or None).

    No model named, nothing else that needs one: a model that does not fit is replaced by the largest that does, with
    one line saying so. A model somebody named (-m, a text model, --accurate, --translate) is never changed, only warned
    about. When the memory cannot be found out, nothing happens at all."""
    info = ram.detect()
    if info is None:
        return str(model), None
    minutes = ram.media_minutes(src) if src else None
    # Asked only when the CPU numbers say no: does a discrete graphics card hold the weights (then RAM is what the "gpu" column says)?
    probe = _once(lambda: ram.gpu_runs(bin, flavor))
    if isinstance(model, _Unchosen) and not (text_model or accurate or translate):
        pick, say = ram.choose_default(str(model), info, minutes, probe)
        _tell(log, say)
        return pick, (info, probe)
    for name in (model, text_model):
        if name:
            _tell(log, ram.warning(name, info, minutes, probe))
    return str(model), (info, probe)


def speaker_count(speakers: bool | int) -> int | None:
    """How many people speak, from the `speakers` argument; None = find out."""
    if speakers is True or not speakers:
        return None
    if not isinstance(speakers, int) or not 1 <= speakers <= 20:
        raise ValueError(f"speakers must be true, or the number of people who speak (1 to 20), not {speakers!r}")
    return speakers


def transcribe_file(
    src: str | Path,
    lang: str = "auto",
    model: str = DEFAULT_MODEL,
    text_model: str | None = None,
    accurate: bool = False,
    formats: list[str] | None = None,
    out: str | Path | None = None,
    device: str | int = "auto",
    bin: str | None = None,
    flavor: str | None = None,
    verbose: bool = False,
    log: Callable[[str], None] = print,
    max_line_chars: int | None = None,
    prompt: str | None = None,
    translate: bool = False,
    progress: Callable[[float], None] | None = None,
    speakers: bool | int = False,
) -> dict:
    """Transcribe one audio/video file. Returns a summary dict (files written, language, device, segments, text).

    speakers: True labels who spoke when ("Speaker 1", "Speaker 2", ...); a number says how many people speak, which
    makes fewer mistakes with two to four people. If the labels fail, the transcript is written without them and
    speakers_note says why.

    progress, when given, is called with how far the file is, 0 to 100 (never going back), from whisper-cli's
    own progress output. With a text model the timing pass is the first 40 and the text pass the rest."""
    src = Path(src).expanduser()
    if not src.is_file():
        raise FileNotFoundError(f"no such file: {src}")
    base = Path(out).expanduser() if out else src.with_suffix("")
    # Before any download or inference: -o into a folder that does not exist used to fail at the very end with a
    # bare "[Errno 2] ... .srt", throwing away a transcription that may have taken minutes.
    base.parent.mkdir(parents=True, exist_ok=True)
    count = speaker_count(speakers)
    if translate:
        if text_model:
            raise ValueError("translate cannot be combined with a text model (fine-tunes write the source language)")
        if models.ALIASES.get(model, model) == "large-v3-turbo":   # turbo was not trained for translation
            model = "large-v3"
            log("translate: using large-v3 (turbo does not translate)")
    model, mem = _memory(model, text_model, accurate, translate, log, src, bin, flavor)
    binary, timing, found = setup(model, bin, flavor)
    dev = backend.pick_device(found) if device in ("auto", None) else _device_id(device, found)
    gpu = next((d for d in found if d["id"] == dev), found[0])
    if lang == "auto":
        lang = transcribe.detected_language(binary, timing, src, dev)
        log(f"language: {lang}")
    beam = 5 if translate and accurate else None
    accurate_note = None
    # A fine-tune is fetched before the first pass: a download that fails must not cost a finished transcription.
    tm = _fine_tune(text_model, binary) if text_model else None
    if accurate and not text_model and not translate:
        wanted = models.ACCURATE.get(lang)
        missing = None
        if wanted:
            try:
                tm = _fine_tune(wanted, binary)
                text_model = wanted                     # fine-tune text + turbo timing
                _tell(log, mem and ram.warning(text_model, mem[0], ram.media_minutes(src), mem[1]))
            except models.NotDownloaded as e:
                missing = e
        if not text_model:                              # no fine-tune for the language, or it could not be had now
            if model == "turbo":
                # Without a connection (or with a full disk) large-v3 is only a way out when it is already here: its
                # own 3.1 GB download would be a bigger one than the one that just failed. A 404 is not that case.
                if missing and not isinstance(missing, models.NotOnServer) and not models.path_for("large-v3").exists():
                    raise models.NotDownloaded(f"{missing}\nTo transcribe now, less accurately, turn accurate mode off "
                                               f"(leave out --accurate).")
                model, beam = "large-v3", 5
                _tell(log, mem and ram.warning(model, mem[0], ram.media_minutes(src), mem[1]))
                timing = models.ensure(model, _quantizer(binary))
            elif wanted and models.resolve(model)[0] == "large-v3":
                beam = 5
            if missing:
                accurate_note = models.accurate_fallback(lang, models.resolve(model)[0], missing)
                log(accurate_note)
    if speakers:                                        # a download that fails must not cost a finished transcription
        speaker_labels.ensure()
    t0 = time.time()
    log(f"transcribing with {model} on {gpu['backend']} {gpu['name']} ...")
    more: dict = {}   # only passed when asked for, so callers and stand-ins that predate progress keep working
    reached = [0.0]

    def span(lo: float, hi: float) -> Callable[[float], None]:
        def report(pct: float) -> None:
            now = lo + (hi - lo) * min(max(pct, 0.0), 100.0) / 100
            if now > reached[0]:
                reached[0] = now
                progress(now)
        return report
    said = 100.0 if not speakers else 75.0             # what the speech takes of the 100; the speakers get the rest
    first = 0.4 * said if text_model else said
    if progress:
        more["progress"] = span(0.0, first)
    segs = transcribe.run(binary, timing, src, lang, dev, beam=beam, verbose=verbose, prompt=prompt,
                          translate=translate, **more)
    meta = {"tool": f"babelscribe {__version__}", "model": model, "lang": lang, "device": f"{gpu['backend']} {gpu['name']}"}
    if translate:
        meta["translate"] = "en"
    if text_model:
        _, ft = models.resolve(text_model)
        log(f"text pass with {text_model} ...")
        if progress:
            more["progress"] = span(first, said)
        segs = hybrid.run(binary, tm, src, segs, ft["lang"] if ft else lang, dev, (ft or {}).get("beam"), verbose,
                          prompt=prompt, **more)
        meta["text_model"] = text_model
    speakers_note = None
    if speakers:
        log("finding the speakers ...")
        try:
            segs, n = speaker_labels.label(segs, speaker_labels.turns(
                src, count, progress=span(said, 100.0) if progress else None))
            meta["speakers"] = n
            log(f"speakers: {n}")
        except (RuntimeError, OSError, subprocess.CalledProcessError) as e:
            speakers_note = f"the transcript has no speaker labels: {e}"
            log(speakers_note)
    files = writers.write(
        segs,
        base,
        formats or ["srt", "json"],
        meta,
        max_line_chars=max_line_chars,
    )
    if progress:
        span(100.0, 100.0)(100.0)
    took = time.time() - t0
    log(f"{len(segs)} segments in {took:.1f}s -> " + ", ".join(str(f) for f in files))
    return {**meta, "files": [str(f) for f in files], "segments": len(segs), "seconds": round(took, 1),
            "text": writers.transcript([{**s, "text": s["text"].strip()} for s in segs]),
            **({"accurate_note": accurate_note} if accurate_note else {}),
            **({"speakers_note": speakers_note} if speakers_note else {})}
