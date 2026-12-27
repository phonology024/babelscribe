"""Speaker labels: who spoke when (`--speakers`). Labels are turns ("Speaker 1"), not identities.

sherpa-onnx finds the turns: a segmentation model marks where voices change, an embedding model turns each stretch into
a voice print, and prints that are close enough count as one speaker. It runs on the CPU, the same on every computer.
Like whisper-cli it is a ready-made program that is downloaded on first use and checked against its sha256; so are the
two models. The numbers behind the choices here are in docs/speaker-diarization.md."""
from __future__ import annotations

import contextlib
import itertools
import math
import os
import platform
import re
import shutil
import tarfile
import tempfile
from pathlib import Path
from typing import Callable

from . import backend, download, models, transcribe

SHERPA_TAG = "v2.0.4"
SHERPA = "https://github.com/k2-fsa/sherpa-onnx/releases/download"
PROGRAMS = {    # (system, arch): (release file, sha256)
    ("windows", "x64"): ("win-x64-shared-MT-Release", "111d4a471e049b65137bef589837f4fdcab4d4732cc4e4a7f2412f16063d41bc"),
    ("windows", "arm64"): ("win-arm64-shared-MT-Release", "3d47e4be9a235fbee895c3e0ab066480bcca29cde768acd9609645ddf51259a1"),
    ("linux", "x64"): ("linux-x64-shared", "941e4d2617bd6cc7a57c0b5db13d1066cecaf1972c500e885bbfd754d441f4d0"),
    ("linux", "arm64"): ("linux-aarch64-shared-cpu", "e17a7c8a8871863f7d6ea5521d33b1ac9700dbf5ee131772834fbe17a1eced4e"),
    ("macos", "arm64"): ("osx-arm64-shared", "c90764fa60b1a9df34e67e2770a41d1f55e7e412c0f8a38cf43415b5ab8e028e"),
    ("macos", "x64"): ("osx-x64-shared", "c4b5c47486516affccd26200e14dd0c4553fee1e8239bce901dac4e9948d7bf5"),
}
EXE = "sherpa-onnx-offline-speaker-diarization" + (".exe" if os.name == "nt" else "")
MODEL_DIR = models.MODELS / "speakers"
SEGMENTATION = {"file": "pyannote-segmentation-3-0.onnx",
                "url": f"{SHERPA}/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2",
                "member": "sherpa-onnx-pyannote-segmentation-3-0/model.onnx", "licence": "MIT",
                "sha256": "24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488"}
EMBEDDING = {"file": "3dspeaker-campplus-zh-en.onnx",
             "url": f"{SHERPA}/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx", "licence": "Apache-2.0",
             "sha256": "53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b"}
# How different two voices must be to count as two people. The more someone says, the more their own voice varies: with
# 0.65 for everything, a 39 minute meeting of four became twelve people. So: 0.65 up to 5 minutes, 0.1 more each time
# the length doubles, 1.0 at most.
THRESHOLD, THRESHOLD_STEP, THRESHOLD_MAX = 0.65, 0.1, 1.0
WINDOW_SHIFT = 0.25  # of the 10 s window (sherpa-onnx: 0.1); about twice as fast, no less accurate in our test
THREADS = 4
MIN_TURN = 0.5       # seconds; a shorter piece of a sentence with another speaker is timing noise
SNAP_WORDS, SNAP_SECONDS = 4, 1.5   # how far a change of speaker may move to fall on the end of a sentence
SENTENCE_END = re.compile(r"""[.?!…。？！।]["'”’)]*$""")


def _system() -> tuple[str, str]:
    system = {"Windows": "windows", "Linux": "linux", "Darwin": "macos"}.get(platform.system(), platform.system().lower())
    return system, "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x64"


def _fetch(url: str, ready: Path, sha256: str, what: str, install: Callable[[Path], None]) -> None:
    """Download url (continuing a stopped download), check it, then let install(downloaded file) create `ready`."""
    ready.parent.mkdir(parents=True, exist_ok=True)
    with download.lock(ready.parent / (ready.name + ".lock"), what):
        if ready.exists():                                # another babelscribe finished it while we waited
            return
        part = ready.parent / f"{ready.name}.{sha256[:12]}.part"
        try:
            download.fetch(url, part, sha256, what)
        except download.NotFound:
            raise SystemExit(f"{what} was not found at {url} (HTTP 404). Update babelscribe and run it again.") from None
        except download.ChecksumMismatch as e:
            raise SystemExit(f"{what}: checksum mismatch, nothing was installed.\n  expected sha256 {sha256}\n"
                             f"  downloaded      {e.got}\nRun it again; if it keeps happening, something between this "
                             f"computer and github.com is changing the file (a proxy or a sign-in page).") from None
        install(part)
        with contextlib.suppress(OSError):
            part.unlink()


def _take(archive: Path, wanted: Callable[[str], bool], into: Path) -> list[str]:
    """Unpack the wanted files of a .tar.bz2 as into/bin/NAME or into/lib/NAME, whatever paths the archive holds."""
    taken = []
    with tarfile.open(archive, "r:bz2") as tar:
        for member in tar:
            if member.isfile() and wanted(member.name):
                parts = Path(member.name).parts
                target = into / (parts[-2] if len(parts) > 1 and parts[-2] in ("bin", "lib") else "") / parts[-1]
                target.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(member) as source, open(target, "wb") as f:
                    shutil.copyfileobj(source, f)
                taken.append(target.name)
    return taken


def _program_file(name: str) -> bool:
    """Of an archive with two dozen programs: the one for speakers and the library it loads."""
    return bool(name.endswith("/bin/" + EXE) or name.endswith("/bin/onnxruntime.dll")
                or re.search(r"/lib/libonnxruntime[^/]*\.(so|dylib)$", name))


def program() -> Path:
    """sherpa-onnx's speaker program for this computer; downloaded the first time."""
    own = os.environ.get("BABELSCRIBE_SPEAKERS_BIN")
    if own:
        if not Path(own).is_file():
            raise SystemExit(f"BABELSCRIBE_SPEAKERS_BIN: no such file: {own}")
        return Path(own)
    if _system() not in PROGRAMS:
        raise SystemExit(f"speaker labels: there is no ready-made sherpa-onnx for {'-'.join(_system())}. Build it "
                         f"yourself and set BABELSCRIBE_SPEAKERS_BIN to its {EXE}.")
    name, sha256 = PROGRAMS[_system()]
    folder = backend.CACHE / "speakers" / f"sherpa-onnx-{SHERPA_TAG}-{name}"

    def install(archive: Path) -> None:
        staging = folder.with_name(folder.name + ".new")
        backend._rmtree(staging)
        if EXE not in _take(archive, _program_file, staging):
            backend._rmtree(staging)
            raise SystemExit(f"{archive.name} holds no {EXE}; nothing was installed.")
        (staging / "bin" / EXE).chmod(0o755)
        backend._move_into_place(staging, folder)
    if not folder.exists():
        print(f"downloading the speaker program (sherpa-onnx {SHERPA_TAG}, Apache-2.0) ...")
        _fetch(f"{SHERPA}/{SHERPA_TAG}/sherpa-onnx-{SHERPA_TAG}-{name}.tar.bz2", folder, sha256, "the speaker program", install)
    return folder / "bin" / EXE


def _model(m: dict) -> Path:
    path = MODEL_DIR / m["file"]
    if not path.exists():
        def install(part: Path) -> None:
            if "member" not in m:
                part.replace(path)
                return
            with tempfile.TemporaryDirectory(dir=MODEL_DIR) as d:
                _take(part, lambda n: n == m["member"], Path(d))
                (Path(d) / Path(m["member"]).name).replace(path)
        print(f"downloading the speaker model {path.stem} ({m['licence']}) ...")
        _fetch(m["url"], path, m["sha256"], f"speaker model {path.stem}", install)
    return path


def ensure() -> tuple[Path, Path, Path]:
    """The program and its two models, downloaded when they are not here yet."""
    return program(), _model(SEGMENTATION), _model(EMBEDDING)


def _within_reach(model: Path, folder: str) -> str:
    """The speaker program cannot open a path with letters outside the system's own code page on Windows (a user name in
    Thai is enough). It runs inside `folder` and gets such a model there, under its plain file name."""
    if os.name != "nt" or str(model).isascii():
        return str(model)
    try:
        os.link(model, Path(folder) / model.name)
    except OSError:                                       # another drive, or a file system without links
        shutil.copyfile(model, Path(folder) / model.name)
    return model.name


def threshold_for(seconds: float) -> float:
    return round(min(THRESHOLD_MAX, THRESHOLD + THRESHOLD_STEP * math.log2(max(1.0, seconds / 300))), 3)


def turns(media: str | Path, count: int | None = None, threshold: float | None = None,
          progress: Callable[[float], None] | None = None) -> list[tuple[float, float, int]]:
    """[(start, end, speaker number)] in time order. count: how many people speak, when it is known.

    Asked for exactly N speakers, sherpa-onnx gives one to a laugh or a cough and makes one person of two. So it finds
    them by itself first, and the N who speak most stay; only when it finds fewer is it asked for N."""
    exe, segmentation, embedding = (p.resolve() for p in ensure())
    with tempfile.TemporaryDirectory() as d:
        segmentation, embedding = _within_reach(segmentation, d), _within_reach(embedding, d)
        wav = Path(d) / "in.wav"
        transcribe.to_wav16k(Path(media), wav)
        threads = min(THREADS, os.cpu_count() or 1)
        by_voice = f"--clustering.cluster-threshold={threshold or threshold_for(wav.stat().st_size / 32000)}"
        cmd = [str(exe), f"--segmentation.pyannote-model={segmentation}", f"--segmentation.num-threads={threads}",
               f"--segmentation.pyannote-window-shift-ratio={WINDOW_SHIFT}",
               f"--embedding.model={embedding}", f"--embedding.num-threads={threads}",
               by_voice, wav.name]
        found: list[tuple[float, float, int]] = []

        def on_line(line: str) -> None:
            turn = re.match(r"\s*([\d.]+) -- ([\d.]+) speaker_(\d+)", line)
            if turn:
                found.append((float(turn[1]), float(turn[2]), int(turn[3])))
            elif progress and (pct := re.match(r"\s*progress ([\d.]+)%", line)):
                progress(float(pct[1]))
        transcribe.run_cli(cmd, on_line=on_line, name="the speaker program", cwd=d)
        if count and len({k for *_, k in found}) < count:
            cmd[cmd.index(by_voice)] = f"--clustering.num-clusters={count}"
            found.clear()
            transcribe.run_cli(cmd, on_line=on_line, name="the speaker program", cwd=d)
    return _the_main(sorted(found), count) if count else sorted(found)


def _the_main(turns: list[tuple[float, float, int]], count: int) -> list[tuple[float, float, int]]:
    """The turns with only the `count` people who speak most; what the others said goes to whoever speaks next to it."""
    total: dict[int, float] = {}
    for a, b, k in turns:
        total[k] = total.get(k, 0.0) + b - a
    stay = set(sorted(total, key=lambda k: total[k])[-count:])
    main = [t for t in turns if t[2] in stay]
    return [t if t[2] in stay else (t[0], t[1], min(main, key=lambda m: max(m[0] - t[1], t[0] - m[1]))[2]) for t in turns]


def _at(t: float, turns: list, before: int | None) -> int | None:
    """Who speaks at time t. Two at once: whoever was speaking already. Nobody: the nearest turn."""
    now = [k for a, b, k in turns if a <= t <= b]
    if now:
        return before if before in now else now[0]
    return min(turns, key=lambda x: max(x[0] - t, t - x[1]))[2]


def _most(start: float, end: float, turns: list, before: int | None) -> int | None:
    """Who speaks the longest between start and end."""
    said: dict[int, float] = {}
    for a, b, k in turns:
        said[k] = said.get(k, 0.0) + max(0.0, min(b, end) - max(a, start))
    top = max(said, key=lambda k: said[k])
    return top if said[top] > 0 else _at((start + end) / 2, turns, before)


def label(segs: list[dict], turns: list[tuple[float, float, int]]) -> tuple[list[dict], int]:
    """The segments with a "speaker" each ("Speaker 1" is who speaks first), and how many speakers there are.

    A segment in which the speaker changes is cut there, by its word timings. Those are a few tenths of a second off,
    so a change moves to the end of a sentence when one is near (SNAP_WORDS, SNAP_SECONDS), and part of a sentence
    shorter than MIN_TURN stays with its neighbour. Without punctuation (Thai), a segment's end counts as one."""
    if not turns or not segs:
        return [dict(s) for s in segs], 0
    said, last = [], None                                 # every word: [segment index, text, start, end, speaker]
    for i, s in enumerate(segs):
        if s.get("words"):
            for text, a, b in s["words"]:
                last = _at((a + b) / 2, turns, last)
                said.append((i, text, a, b, last))
        else:                                             # accurate mode's Thai and Hindi: no word timings, so no cuts
            last = _most(s["start"], s["end"], turns, last)
            said.append((i, s["text"], s["start"], s["end"], last))
    ends = {0, len(said)} | {i + 1 for i, w in enumerate(said) if SENTENCE_END.search(w[1].strip())}
    if len(ends) < 3:
        ends |= {i for i in range(1, len(said)) if said[i][0] != said[i - 1][0]}

    runs: list[list[int]] = []                            # [first word, last word + 1, speaker]
    for i, w in enumerate(said):
        if runs and runs[-1][2] == w[4]:
            runs[-1][1] = i + 1
        else:
            runs.append([i, i + 1, w[4]])

    def when(i: int) -> float:
        return said[i][2] if i < len(said) else said[-1][3]
    for before, after in zip(runs, runs[1:]):
        at = after[0]
        if at not in ends and segs[said[at][0]].get("words"):
            near = [i for i in range(max(before[0], at - SNAP_WORDS), min(after[1], at + SNAP_WORDS) + 1)
                    if i in ends and abs(when(i) - when(at)) <= SNAP_SECONDS]
            if near:
                before[1] = after[0] = min(near, key=lambda i: abs(when(i) - when(at)))
    runs = _joined([r for r in runs if r[1] > r[0]])

    def length(r: list[int]) -> float:
        return said[r[1] - 1][3] - said[r[0]][2]
    while len(runs) > 1:                                  # the shortest scrap joins its longer neighbour
        scraps = [i for i, r in enumerate(runs) if length(r) < MIN_TURN and not (r[0] in ends and r[1] in ends)]
        if not scraps:
            break
        k = min(scraps, key=lambda i: length(runs[i]))
        into = runs[max((i for i in (k - 1, k + 1) if 0 <= i < len(runs)), key=lambda i: length(runs[i]))]
        into[0], into[1] = min(into[0], runs[k][0]), max(into[1], runs[k][1])
        del runs[k]
        runs = _joined(runs)

    names: dict[int, str] = {}
    out = []
    for first, end, k in runs:
        name = names.setdefault(k, f"Speaker {len(names) + 1}")
        for i, group in itertools.groupby(said[first:end], key=lambda w: w[0]):
            s, words = segs[i], [list(w[1:4]) for w in group]
            whole = s.get("words") or []
            if len(words) >= len(whole):
                out.append({**s, "speaker": name})
                continue
            text = "".join(w[0] for w in words).strip()
            if text:
                out.append({**s, "start": s["start"] if words[0] == list(whole[0]) else words[0][1],
                            "end": s["end"] if words[-1] == list(whole[-1]) else words[-1][2],
                            "text": text, "words": words, "speaker": name})
    return out, len(names)


def _joined(runs: list[list[int]]) -> list[list[int]]:
    """Runs next to each other by the same speaker, as one."""
    out: list[list[int]] = []
    for r in runs:
        if out and out[-1][2] == r[2]:
            out[-1][1] = r[1]
        else:
            out.append(r)
    return out
