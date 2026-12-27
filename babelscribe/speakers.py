"""Speaker labels: who spoke when (`--speakers`). Labels are turns ("Speaker 1"), not identities.

sherpa-onnx finds the turns: a segmentation model marks where voices change, an embedding model turns each stretch into
a voice print, and prints that are close enough count as one speaker. It runs on the CPU, the same on every computer.
Like whisper-cli it is a ready-made program that is downloaded on first use and checked against its sha256; so are the
two models. The numbers behind the choices here are in docs/speaker-diarization.md."""
from __future__ import annotations

import contextlib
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
THRESHOLD = 0.65     # how different two voices must be to count as two people: lower finds more speakers
WINDOW_SHIFT = 0.25  # of the 10 s window (sherpa-onnx: 0.1); about twice as fast, no less accurate in our test
THREADS = 4
MIN_TURN = 0.5       # seconds; inside a segment, a shorter change of speaker is timing noise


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


def turns(media: str | Path, count: int | None = None, threshold: float | None = None,
          progress: Callable[[float], None] | None = None) -> list[tuple[float, float, int]]:
    """[(start, end, speaker number)] in time order. count: how many people speak, when it is known."""
    exe, segmentation, embedding = (p.resolve() for p in ensure())
    with tempfile.TemporaryDirectory() as d:
        segmentation, embedding = _within_reach(segmentation, d), _within_reach(embedding, d)
        wav = Path(d) / "in.wav"
        transcribe.to_wav16k(Path(media), wav)
        threads = min(THREADS, os.cpu_count() or 1)
        cmd = [str(exe), f"--segmentation.pyannote-model={segmentation}", f"--segmentation.num-threads={threads}",
               f"--segmentation.pyannote-window-shift-ratio={WINDOW_SHIFT}",
               f"--embedding.model={embedding}", f"--embedding.num-threads={threads}",
               f"--clustering.num-clusters={count}" if count else f"--clustering.cluster-threshold={threshold or THRESHOLD}",
               wav.name]
        found: list[tuple[float, float, int]] = []

        def on_line(line: str) -> None:
            turn = re.match(r"\s*([\d.]+) -- ([\d.]+) speaker_(\d+)", line)
            if turn:
                found.append((float(turn[1]), float(turn[2]), int(turn[3])))
            elif progress and (pct := re.match(r"\s*progress ([\d.]+)%", line)):
                progress(float(pct[1]))
        transcribe.run_cli(cmd, on_line=on_line, name="the speaker program", cwd=d)
    return sorted(found)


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

    A segment in which the speaker changes is cut there, by its word timings. Word timings are a few tenths of a
    second off, so a word or two that would belong to someone else for less than MIN_TURN stays where it is."""
    if not turns or not segs:
        return [dict(s) for s in segs], 0
    who, last = [], None                                  # [segment index, first word, last word + 1, speaker, seconds]
    for i, s in enumerate(segs):
        words = s.get("words")
        if not words:                                     # accurate mode's Thai and Hindi: no word timings, so no cuts
            last = _most(s["start"], s["end"], turns, last)
            who.append([i, 0, 0, last])
            continue
        runs: list[list] = []
        for j, (_, a, b) in enumerate(words):
            last = _at((a + b) / 2, turns, last)
            if runs and runs[-1][3] == last:
                runs[-1][2] = j + 1
            else:
                runs.append([i, j, j + 1, last])
        length = lambda r: words[r[2] - 1][2] - words[r[1]][1]                       # noqa: E731
        while len(runs) > 1:                              # the shortest scrap joins its longer neighbour
            k = min(range(len(runs)), key=lambda x: length(runs[x]))
            if length(runs[k]) >= MIN_TURN:
                break
            near = [x for x in (k - 1, k + 1) if 0 <= x < len(runs)]
            into = runs[max(near, key=lambda x: length(runs[x]))]
            into[1], into[2] = min(into[1], runs[k][1]), max(into[2], runs[k][2])
            del runs[k]
            for x in range(len(runs) - 1, 0, -1):         # its two neighbours may now be the same person
                if runs[x][3] == runs[x - 1][3]:
                    runs[x - 1][2] = runs[x][2]
                    del runs[x]
        who += runs
        last = runs[-1][3]
    names: dict[int, str] = {}
    out = []
    for i, a, b, k in who:
        name = names.setdefault(k, f"Speaker {len(names) + 1}")
        s, words = segs[i], segs[i].get("words") or []
        if not words or (a == 0 and b == len(words)):
            out.append({**s, "speaker": name})
            continue
        text = "".join(w[0] for w in words[a:b]).strip()
        if text:
            out.append({**s, "start": s["start"] if a == 0 else words[a][1],
                        "end": s["end"] if b == len(words) else words[b - 1][2],
                        "text": text, "words": words[a:b], "speaker": name})
    return out, len(names)
