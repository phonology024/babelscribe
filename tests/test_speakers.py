"""--speakers: who spoke when. The speaker program is replaced by its output; tests/smoke and CI run the real one."""
import io
import json
import os
import tarfile
import tempfile
from pathlib import Path

import pytest

from babelscribe import api, cli, convert, download, llm_translate, speakers, transcribe, writers


def seg(start, end, *words):
    """A segment whose words share its time equally."""
    step = (end - start) / len(words)
    timed = [[w, round(start + i * step, 3), round(start + (i + 1) * step, 3)] for i, w in enumerate(words)]
    return {"start": start, "end": end, "text": "".join(words).strip(), "words": timed}


def said(segs):
    return [(s["speaker"], s["text"]) for s in segs]


def test_speakers_are_numbered_in_the_order_they_first_speak():
    segs = [seg(0, 2, " Hello", " there"), seg(2, 4, " Hi", " you"), seg(4, 6, " So", " then")]
    out, n = speakers.label(segs, [(0, 2, 7), (2, 4, 3), (4, 6, 7)])
    assert n == 2
    assert said(out) == [("Speaker 1", "Hello there"), ("Speaker 2", "Hi you"), ("Speaker 1", "So then")]
    assert "speaker" not in segs[0], "the segments given are not changed"


def test_a_segment_is_cut_where_the_speaker_changes():
    out, _ = speakers.label([seg(0, 4, " How", " are", " you?", " Fine,", " thank", " you.")], [(0, 2, 0), (2, 4, 1)])
    assert said(out) == [("Speaker 1", "How are you?"), ("Speaker 2", "Fine, thank you.")]
    assert (out[0]["start"], out[0]["end"], out[1]["start"], out[1]["end"]) == (0, 2, 2, 4)
    assert "".join(w[0] for s in out for w in s["words"]) == " How are you? Fine, thank you."


def test_a_scrap_shorter_than_a_turn_stays_with_its_sentence():
    out, n = speakers.label([seg(0, 5, *[f" w{i}" for i in range(20)])], [(0, 2.4, 0), (2.4, 2.7, 1), (2.7, 5, 0)])
    assert n == 1 and len(out) == 1


def test_two_at_once_is_whoever_was_speaking_and_silence_is_the_nearest():
    out, _ = speakers.label([seg(0, 4, " a", " b"), seg(4, 6, " c", " d"), seg(20, 21, " e")],
                            [(0, 6, 0), (3, 6, 1), (18, 19, 1)])
    assert [s["speaker"] for s in out] == ["Speaker 1", "Speaker 1", "Speaker 2"]


def test_segments_without_word_timings_are_labelled_whole():
    out, _ = speakers.label([{"start": 0, "end": 4, "text": "accurate text", "words": []}], [(0, 1, 0), (1, 4, 1)])
    assert said(out) == [("Speaker 1", "accurate text")] and out[0]["words"] == []


def test_no_turns_no_labels():
    segs = [seg(0, 1, " x")]
    assert speakers.label(segs, []) == (segs, 0)


LABELLED = [{**seg(0, 2, " Hello", " there"), "speaker": "Speaker 1"}, {**seg(2, 3, " General"), "speaker": "Speaker 1"},
            {**seg(3, 5, " Hi", " you"), "speaker": "Speaker 2"}]


def test_files_say_who_speaks_where_it_changes(tmp_path):
    srt, vtt, txt, ass, js = (p.read_text(encoding="utf-8") for p in writers.write(
        LABELLED, tmp_path / "x", ["srt", "vtt", "txt", "ass", "json"], {"lang": "en"}))
    for text in (srt, vtt):
        assert "\nSpeaker 1: Hello there\n" in text and "\nGeneral\n" in text and "\nSpeaker 2: Hi you\n" in text
    assert txt == "Speaker 1: Hello there General\n\nSpeaker 2: Hi you\n"
    assert "}Speaker 2: Hi" in ass
    saved = json.loads(js)["segments"]
    assert [s["speaker"] for s in saved] == ["Speaker 1", "Speaker 1", "Speaker 2"]
    assert saved[0]["text"] == "Hello there" and saved[0]["words"][0][0] == " Hello", "the label is not in the JSON's text"


def test_the_label_counts_for_the_line_width(tmp_path):
    segs = [{**seg(0, 6, *[" word"] * 12), "speaker": "Speaker 1"}]
    (p,) = writers.write(segs, tmp_path / "x", ["srt"], {"lang": "en"}, max_line_chars=20)
    lines = [x for x in p.read_text(encoding="utf-8").splitlines() if "word" in x]
    assert lines[0].startswith("Speaker 1: word") and max(map(len, lines)) <= 20


def test_files_without_speakers_are_what_they_were(tmp_path):
    segs = [seg(0, 1, " a"), seg(1, 2, " b")]
    (p,) = writers.write(segs, tmp_path / "x", ["txt"], {"lang": "en"})
    assert p.read_text(encoding="utf-8") == "a\nb\n"


def saved(tmp_path, segs=LABELLED):
    p = tmp_path / "talk.json"
    p.write_text(json.dumps({"meta": {"lang": "en"}, "segments": segs}), encoding="utf-8")
    return p


def test_real_names_go_on_the_speakers_and_stay(tmp_path):
    p = saved(tmp_path)
    convert.convert_file(p, ["txt"], speaker_names=["Anna", " Ben "])
    assert (tmp_path / "talk.txt").read_text(encoding="utf-8") == "Anna: Hello there General\n\nBen: Hi you\n"
    cli.main(["convert", str(p), "-f", "srt"])                       # a later run, without the names
    assert "Ben: Hi you" in (tmp_path / "talk.srt").read_text(encoding="utf-8")
    cli.main(["convert", str(p), "-f", "txt", "--speaker-names", ",Bob"])
    assert (tmp_path / "talk.txt").read_text(encoding="utf-8").endswith("Bob: Hi you\n")


def test_names_that_do_not_fit_are_refused(tmp_path):
    with pytest.raises(ValueError, match="3 names for 2 speaker"):
        convert.convert_file(saved(tmp_path), speaker_names=["a", "b", "c"])
    with pytest.raises(ValueError, match="no speaker labels"):
        convert.convert_file(saved(tmp_path, [seg(0, 1, " x")]), speaker_names=["a"])


def test_a_translation_keeps_the_speakers(tmp_path, monkeypatch):
    monkeypatch.setattr(llm_translate, "find_endpoint", lambda *a, **k: ("http://127.0.0.1:1/v1", ["m"]))
    monkeypatch.setattr(llm_translate, "translate_texts", lambda texts, *a, **k: [t.upper() for t in texts])
    r = llm_translate.translate_file(saved(tmp_path), "es", formats=["txt"], log=lambda m: None)
    assert Path(r["files"][0]).read_text(encoding="utf-8") == "Speaker 1: HELLO THERE GENERAL\n\nSpeaker 2: HI YOU\n"


@pytest.fixture
def engine(monkeypatch, tmp_path):
    """transcribe_file with a stubbed whisper and a stubbed speaker program; returns what the latter was asked."""
    asked = {}
    monkeypatch.setattr(api.ram, "detect", lambda: None)
    monkeypatch.setattr(api, "setup", lambda *a, **k: (Path("whisper-cli"), Path("m.bin"), [{"backend": "cpu", "id": 0, "name": "CPU"}]))
    monkeypatch.setattr(transcribe, "run", lambda *a, progress=None, **k: (progress and progress(100.0),
                                                                          [seg(0, 2, " Hello"), seg(2, 4, " Hi")])[1])
    monkeypatch.setattr(speakers, "ensure", lambda: asked.update(ready=True))

    def turns(media, count=None, threshold=None, progress=None):
        asked["count"] = count
        if progress:
            progress(50.0)
        return [(0, 2, 0), (2, 4, 1)]
    monkeypatch.setattr(speakers, "turns", turns)
    asked["src"] = tmp_path / "talk.wav"
    asked["src"].write_bytes(b"")
    return asked


def test_transcribe_file_labels_only_when_asked(engine):
    r = api.transcribe_file(engine["src"], lang="en", log=lambda m: None)
    assert "ready" not in engine and "speakers" not in r and r["text"] == "Hello\nHi"
    seen = []
    r = api.transcribe_file(engine["src"], lang="en", log=lambda m: None, speakers=True, progress=seen.append)
    assert r["speakers"] == 2 and r["text"] == "Speaker 1: Hello\n\nSpeaker 2: Hi" and engine["count"] is None
    assert seen == [75.0, 87.5, 100.0]
    api.transcribe_file(engine["src"], lang="en", log=lambda m: None, speakers=3)
    assert engine["count"] == 3


def test_labels_that_fail_do_not_cost_the_transcript(engine, monkeypatch):
    monkeypatch.setattr(speakers, "turns", lambda *a, **k: (_ for _ in ()).throw(RuntimeError("the speaker program failed")))
    r = api.transcribe_file(engine["src"], lang="en", log=lambda m: None, speakers=True)
    assert "the speaker program failed" in r["speakers_note"] and r["text"] == "Hello\nHi" and "speakers" not in r


@pytest.mark.parametrize("bad", [-1, 21, "two", 2.5])
def test_a_number_of_people_that_makes_no_sense_is_refused_first(engine, bad):
    with pytest.raises(ValueError, match="number of people"):
        api.transcribe_file(engine["src"], lang="en", speakers=bad)


def test_the_command_line(engine, monkeypatch, capsys):
    for args, count in ((["--speakers"], None), (["--speakers", "2"], 2)):
        cli.main([str(engine["src"]), "-l", "en", *args])
        assert engine["count"] == count
    with pytest.raises(SystemExit):                                   # `--speakers FILE` must not take the file for a number
        cli.main(["--speakers", str(engine["src"])])
    assert "after the file" in capsys.readouterr().err


def test_the_command_line_keeps_a_json_to_put_names_in(engine, tmp_path):
    cli.main([str(engine["src"]), "-l", "en", "--speakers", "-f", "txt"])
    cli.main(["convert", str(tmp_path / "talk.json"), "-f", "txt", "--speaker-names=,Ben", "--exit-when-stdin-closes"])
    assert (tmp_path / "talk.txt").read_text(encoding="utf-8") == "Speaker 1: Hello\n\nBen: Hi\n"


@pytest.mark.skipif(os.name != "nt", reason="only Windows has code pages")
def test_a_user_name_in_thai_does_not_reach_the_speaker_program(monkeypatch, tmp_path):
    """It opens files by the system's code page: a model under C:\\Users\\(a name in Thai) was 'Errors in config!'."""
    home = tmp_path / "\u0e2a\u0e21\u0e0a\u0e32\u0e22"
    home.mkdir()
    files = [home / n for n in ("program.exe", "one.onnx", "two.onnx")]
    for f in files:
        f.write_bytes(b"x")
    monkeypatch.setattr(speakers, "ensure", lambda: tuple(files))
    monkeypatch.setattr(transcribe, "to_wav16k", lambda src, dst: dst.write_bytes(b""))
    monkeypatch.setattr(tempfile, "tempdir", str(home))

    def run_cli(cmd, on_line=None, name="", cwd=None):
        given = [a.split("=")[-1] for a in cmd[1:] if a.endswith((".onnx", ".wav"))]
        assert len(given) == 3 and all(a.isascii() and (Path(cwd) / a).is_file() for a in given), given
        on_line("0.031 -- 6.629 speaker_00")
    monkeypatch.setattr(transcribe, "run_cli", run_cli)
    assert speakers.turns("x.mp3") == [(0.031, 6.629, 0)]


def test_a_longer_recording_needs_voices_to_differ_more():
    assert [speakers.threshold_for(60 * m) for m in (0, 3, 5, 10, 20, 40, 600)] == [0.65, 0.65, 0.65, 0.75, 0.85, 0.95, 1.0]


def test_a_segment_without_word_timings_goes_to_who_speaks_most_of_it():
    turns = [(0, 3, 7), (3, 4.4, 8), (4.4, 6, 7)]
    out, n = speakers.label([{"start": 0, "end": 6, "text": "a", "words": []}, {"start": 3.2, "end": 5, "text": "b"}], turns)
    assert ([s["speaker"] for s in out], n) == (["Speaker 1", "Speaker 2"], 2)


def test_what_the_program_prints_is_read(monkeypatch, tmp_path):
    monkeypatch.setattr(speakers, "ensure", lambda: (Path("prog"), Path("seg.onnx"), Path("emb.onnx")))
    monkeypatch.setattr(transcribe, "to_wav16k", lambda src, dst: dst.write_bytes(b"\0" * 32000 * 600))
    ran, pct = [], []

    def run_cli(cmd, on_line=None, name="", cwd=None):
        ran.append(cmd)
        for line in ("OfflineSpeakerDiarizationConfig(...)", "Started", "progress 40.50%", "6.629 -- 22.205 speaker_01",
                     "0.031 -- 6.629 speaker_00", "progress 100.00%", "Duration : 60.000 s"):
            on_line(line + "\n")
    monkeypatch.setattr(transcribe, "run_cli", run_cli)
    assert speakers.turns("x.mp3", progress=pct.append) == [(0.031, 6.629, 0), (6.629, 22.205, 1)] and pct == [40.5, 100.0]
    assert "--clustering.cluster-threshold=0.75" in ran[0]          # ten minutes long
    speakers.turns("x.mp3", count=2)
    assert len(ran) == 2 and ran[1] == ran[0], "it found two by itself"
    assert {k for *_, k in speakers.turns("x.mp3", count=1)} == {1}, "the one who speaks most"
    assert speakers.turns("x.mp3", count=3) == [(0.031, 6.629, 0), (6.629, 22.205, 1)]
    assert "--clustering.num-clusters=3" in ran[-1] and not any("threshold" in c for c in ran[-1])


def test_a_known_number_keeps_those_who_speak_most():
    turns = [(0, 10, 4), (10, 10.5, 9), (11, 20, 2), (20, 21, 7), (21.5, 30, 4)]
    assert speakers._the_main(turns, 2) == [(0, 10, 4), (10, 10.5, 4), (11, 20, 2), (20, 21, 2), (21.5, 30, 4)]


def archive(tmp_path, *names):
    p = tmp_path / "a.tar.bz2"
    with tarfile.open(p, "w:bz2") as t:
        for n in names:
            info = tarfile.TarInfo(n)
            info.size = 3
            t.addfile(info, io.BytesIO(b"abc"))
    return p


def test_the_program_is_unpacked_alone_with_its_library(tmp_path, monkeypatch):
    monkeypatch.setattr(speakers.backend, "CACHE", tmp_path / "cache")
    monkeypatch.delenv("BABELSCRIBE_SPEAKERS_BIN", raising=False)
    monkeypatch.setattr(speakers, "_system", lambda: ("linux", "x64"))
    src = archive(tmp_path, f"s/bin/{speakers.EXE}", "s/bin/sherpa-onnx", "s/bin/onnxruntime.dll", "s/lib/libonnxruntime.so",
                  "s/lib/libsherpa-onnx-c-api.so", "../../evil/bin/onnxruntime.dll")
    fetched = []

    def fetch(url, part, sha256, what, log=print):
        fetched.append((url, sha256))
        part.write_bytes(src.read_bytes())
    monkeypatch.setattr(download, "fetch", fetch)
    exe = speakers.program()
    root = exe.parent.parent
    assert exe.read_bytes() == b"abc" and speakers.program() == exe and len(fetched) == 1
    assert fetched[0][1] == speakers.PROGRAMS["linux", "x64"][1]
    assert sorted(f.relative_to(root).as_posix() for f in root.rglob("*") if f.is_file()) == sorted(
        [f"bin/{speakers.EXE}", "bin/onnxruntime.dll", "lib/libonnxruntime.so"])
    assert not (tmp_path / "evil").exists() and not list((tmp_path / "cache").rglob("*.part"))


def test_a_wrong_checksum_installs_nothing(tmp_path, monkeypatch):
    monkeypatch.setattr(speakers, "MODEL_DIR", tmp_path / "models")
    monkeypatch.setattr(download, "fetch", lambda *a, **k: (_ for _ in ()).throw(download.ChecksumMismatch("beef")))
    with pytest.raises(SystemExit, match="checksum mismatch"):
        speakers._model(speakers.EMBEDDING)
    assert not (tmp_path / "models" / speakers.EMBEDDING["file"]).exists()


def test_a_computer_without_a_ready_made_program_is_told(monkeypatch):
    monkeypatch.delenv("BABELSCRIBE_SPEAKERS_BIN", raising=False)
    monkeypatch.setattr(speakers, "_system", lambda: ("freebsd", "x64"))
    with pytest.raises(SystemExit, match="BABELSCRIBE_SPEAKERS_BIN"):
        speakers.program()


def test_a_change_of_speaker_moves_to_the_end_of_the_sentence_when_it_is_near():
    """Word times are a little off: the turn starts at 2.2 s, in the middle of "to judge."."""
    segs = [seg(0, 4, " From", " outside", " to", " judge.", " Let", " me", " tell", " you.")]
    turns = [(0, 1.4, 0), (1.4, 4, 1)]
    assert said(speakers.label(segs, turns)[0]) == [("Speaker 1", "From outside to judge."), ("Speaker 2", "Let me tell you.")]
    far = [seg(0, 12, " From", " outside", " to", " judge", " it", " all", " and", " then.", " Let", " me", " tell", " you.")]
    assert said(speakers.label(far, [(0, 2.9, 0), (2.9, 12, 1)])[0])[0] == ("Speaker 1", "From outside to")


def test_a_short_whole_sentence_keeps_its_speaker():
    segs = [seg(0, 4, " Ready", " to", " go", " now?"), seg(4, 4.3, " Yes."), seg(4.3, 8, " Good", " then", " we", " start.")]
    out, _ = speakers.label(segs, [(0, 4, 0), (4, 4.3, 1), (4.3, 8, 0)])
    assert [s["speaker"] for s in out] == ["Speaker 1", "Speaker 2", "Speaker 1"]


def test_without_punctuation_a_change_moves_to_the_end_of_a_segment():
    segs = [seg(0, 2, "a", "b", "c", "d"), seg(2, 4, "e", "f", "g", "h")]
    assert said(speakers.label(segs, [(0, 2.4, 0), (2.4, 4, 1)])[0]) == [("Speaker 1", "abcd"), ("Speaker 2", "efgh")]
