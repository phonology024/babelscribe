"""Accurate mode's Thai and Hindi fine-tunes are downloaded ready to use: this project's models-1 pre-release, each file
pinned by sha256. Nothing that does not match is installed or used, and when a download is not possible, accurate mode
says so: with large-v3 when that can be had, otherwise by stopping.

The server is a real one on this computer (test_download.Server), so the real downloader runs. whisper-cli is a
stand-in."""
import errno
import hashlib
import io
import json
import socket
import types
import urllib.error

import pytest

from babelscribe import api, cli, download, hybrid, models, ram, transcribe

from test_download import DATA, SHA, Server

BIG = DATA[::-1]                                        # stands in for large-v3
TUNES = ("thai-pathumma", "thai-thonburian", "hindi-vasista")


def file_of(name):
    return f"ggml-{name}-q8_0.bin"


@pytest.fixture
def world(monkeypatch, tmp_path):
    monkeypatch.setattr(download, "SLEEP", lambda s: None)
    monkeypatch.setenv("no_proxy", "127.0.0.1")
    server = Server({**{file_of(n): DATA for n in TUNES}, "ggml-large-v3.bin": BIG})
    monkeypatch.setattr(models, "MODELS", tmp_path / "models")
    monkeypatch.setattr(models, "PREBUILT", server.url + "/ggml-{name}-q8_0.bin")
    for name in TUNES:
        monkeypatch.setitem(models.FINETUNES[name], "prebuilt", SHA)
    monkeypatch.setattr(models, "GGML", server.url + "/ggml-{name}.bin")
    monkeypatch.setitem(models.SHA256, "large-v3", hashlib.sha256(BIG).hexdigest())
    monkeypatch.setattr(ram, "detect", lambda: None)
    monkeypatch.setattr(api, "_told", set())
    models.MODELS.mkdir()
    audio = tmp_path / "a.wav"
    audio.write_bytes(b"x")
    w = types.SimpleNamespace(server=server, audio=audio, tmp=tmp_path, passes=[], said=[], lang="th")

    monkeypatch.setattr(api, "setup", lambda model, *a, **k: (
        tmp_path / "whisper-cli", models.path_for(model), [{"id": 0, "backend": "cpu", "name": "CPU"}]))
    monkeypatch.setattr(transcribe, "detected_language", lambda *a, **k: w.lang)

    def timing(binary, model, src, lang, dev, beam=None, **k):
        w.passes.append(("timing", model.name, beam, len(server.asked)))
        return [{"start": 0.0, "end": 1.0, "text": "x", "words": []}]

    def text_pass(binary, model, src, segs, *a, **k):
        w.passes.append(("text", model.name))
        return segs
    monkeypatch.setattr(transcribe, "run", timing)
    monkeypatch.setattr(hybrid, "run", text_pass)

    def go(**kw):
        kw.setdefault("lang", "th")
        return api.transcribe_file(audio, formats=["srt", "json"], log=w.said.append, **kw)

    def offline():
        def no_network(request, *a, **k):
            raise urllib.error.URLError(socket.gaierror(11001, "getaddrinfo failed"))
        monkeypatch.setattr(download.urllib.request, "urlopen", no_network)
    w.go, w.offline = go, offline
    yield w
    server.close()


def asked(w):
    return [path.lstrip("/") for path, _ in w.server.asked]


def have_large_v3():
    models.path_for("large-v3").write_bytes(BIG)


def leftovers():
    return sorted(p.name for p in models.MODELS.iterdir() if not p.name.endswith(".lock"))


# ------------------------------------------------------------------------------------------------------ the download

@pytest.mark.parametrize("lang,name", [("th", "thai-pathumma"), ("hi", "hindi-vasista")])
def test_the_first_accurate_run_downloads_the_fine_tune_before_any_transcribing(world, lang, name):
    r = world.go(accurate=True, lang=lang)
    assert asked(world) == [file_of(name)] and models.path_for(name).read_bytes() == DATA
    assert [p[:2] for p in world.passes] == [("timing", "ggml-large-v3-turbo.bin"), ("text", file_of(name))]
    assert world.passes[0][3] == 1, "downloaded before the first pass"
    assert r["text_model"] == name and r["model"] == "turbo" and "accurate_note" not in r
    assert leftovers() == [file_of(name)]


def test_a_detected_language_downloads_its_fine_tune_too(world):
    assert world.go(accurate=True, lang="auto")["text_model"] == "thai-pathumma"


def test_a_text_model_named_by_hand_is_downloaded_before_any_transcribing(world):
    world.go(text_model="thai-thonburian")
    assert asked(world) == [file_of("thai-thonburian")] and world.passes[0][3] == 1


def test_it_is_downloaded_even_where_the_converter_is_installed(world, monkeypatch):
    monkeypatch.setattr(models, "convert_finetune", lambda *a: pytest.fail("converted although a ready file exists"))
    assert models.ensure("hindi-vasista").read_bytes() == DATA


def test_a_fine_tune_without_a_ready_file_is_still_converted(world, monkeypatch):
    done = []
    monkeypatch.setattr(models, "convert_finetune", lambda name, ft, out, q: done.append(name) or out)
    models.ensure("vietnamese-toantam")
    assert done == ["vietnamese-toantam"] and not asked(world)


@pytest.mark.parametrize("name", ["thai-pathumma", "hindi-vasista"])
def test_a_model_that_is_already_here_wins_and_nothing_is_asked_for(world, name):
    """Converted on this computer by an earlier babelscribe (other bytes than the ready file), or downloaded."""
    models.path_for(name).write_bytes(b"converted earlier")
    world.offline()
    r = world.go(accurate=True, lang=name[:2] if name.startswith("th") else "hi")
    assert r["text_model"] == name and models.path_for(name).read_bytes() == b"converted earlier"
    assert not asked(world) and "accurate_note" not in r


def test_an_interrupted_download_is_continued_where_it_stopped(world):
    world.server.plan = [("cut", 300_000), "ok"]
    assert world.go(accurate=True)["text_model"] == "thai-pathumma"
    assert [r for _, r in world.server.asked] == [None, "bytes=300000-"]
    assert models.path_for("thai-pathumma").read_bytes() == DATA


def test_a_download_that_gives_up_keeps_what_arrived_and_the_next_run_continues(world):
    world.server.plan = [("cut", 400_000), 503]
    with pytest.raises(SystemExit) as e:
        world.go(accurate=True)
    part = models.MODELS / f"ggml-thai-pathumma-q8_0.{SHA[:12]}.part"
    assert part.read_bytes() == DATA[:400_000] and not models.path_for("thai-pathumma").exists()
    assert "kept" in str(e.value) and "continue" in str(e.value) and "turn accurate mode off" in str(e.value)
    assert not world.passes and "ggml-large-v3.bin" not in asked(world), "no 3.1 GB download in its place"
    world.server.plan = ["ok"]
    assert world.go(accurate=True)["text_model"] == "thai-pathumma"
    assert world.server.asked[-1][1] == "bytes=400000-" and leftovers() == [file_of("thai-pathumma")]


def test_offline_without_large_v3_stops_before_transcribing_and_says_why(world):
    world.offline()
    with pytest.raises(SystemExit) as e:
        world.go(accurate=True)
    message = str(e.value)
    assert "the download of model thai-pathumma stopped" in message and "internet connection" in message
    assert "turn accurate mode off" in message and not world.passes
    assert not models.path_for("thai-pathumma").exists() and not (world.tmp / "a.srt").exists()


def test_offline_with_large_v3_already_here_uses_it_and_says_so_once(world):
    have_large_v3()
    world.offline()
    r = world.go(accurate=True)
    note = r["accurate_note"]
    assert note.startswith("the Thai fine-tune could not be downloaded; using large-v3, which is less accurate for Thai. ")
    assert "internet connection" in note and "\n" not in note and world.said.count(note) == 1
    assert r["model"] == "large-v3" and "text_model" not in r
    assert [p[:3] for p in world.passes] == [("timing", "ggml-large-v3.bin", 5)]


def test_hindi_is_called_hindi(world):
    have_large_v3()
    world.offline()
    note = world.go(accurate=True, lang="hi")["accurate_note"]
    assert "the Hindi fine-tune" in note and "less accurate for Hindi" in note
    assert set(models.ACCURATE) <= set(models.LANGUAGE_NAMES)


def test_a_file_that_is_gone_from_the_server_falls_back_to_large_v3_even_if_that_is_a_download(world):
    del world.server.files[file_of("thai-pathumma")]
    r = world.go(accurate=True)
    assert asked(world) == [file_of("thai-pathumma"), "ggml-large-v3.bin"]
    assert r["model"] == "large-v3" and "HTTP 404" in r["accurate_note"] and "Update babelscribe" in r["accurate_note"]


@pytest.mark.parametrize("cached", [False, True], ids=["no-large-v3", "large-v3-here"])
def test_a_wrong_checksum_is_an_error_and_nothing_else_is_used(world, cached):
    if cached:
        have_large_v3()
    world.server.files[file_of("thai-pathumma")] = DATA[:-1] + b"!"
    with pytest.raises(SystemExit) as e:
        world.go(accurate=True)
    assert not isinstance(e.value, models.NotDownloaded)
    assert "checksum mismatch, nothing was installed" in str(e.value) and SHA in str(e.value)
    assert not world.passes and "ggml-large-v3.bin" not in asked(world)
    assert leftovers() == (["ggml-large-v3.bin"] if cached else []), "no model and no .part is left"


def test_a_wrong_checksum_after_a_continued_download_starts_again_once_and_then_stops(world):
    part = models.MODELS / f"ggml-thai-pathumma-q8_0.{SHA[:12]}.part"
    part.write_bytes(b"?" * 1000)                       # spoiled bytes on disk: continuing cannot give the right file
    assert models.ensure("thai-pathumma").read_bytes() == DATA
    assert [r for _, r in world.server.asked] == ["bytes=1000-", None]


def test_a_part_of_another_version_is_removed_not_continued(world):
    old = models.MODELS / "ggml-thai-pathumma-q8_0.0123456789ab.part"
    old.write_bytes(b"another release")
    models.ensure("thai-pathumma")
    assert not old.exists() and world.server.asked[0][1] is None


def test_a_full_disk_is_a_download_that_did_not_happen(world, monkeypatch):
    have_large_v3()

    def full(path, mode="r", *a, **k):
        if str(path).endswith(".part") and ("w" in mode or "a" in mode):
            raise OSError(errno.ENOSPC, "No space left on device")
        return io.open(path, mode, *a, **k)
    monkeypatch.setattr(download, "open", full, raising=False)
    r = world.go(accurate=True)
    assert "No space left on device" in r["accurate_note"] and "free some disk space" in r["accurate_note"]
    assert not models.path_for("thai-pathumma").exists()


def test_a_text_model_named_by_hand_is_never_swapped(world):
    have_large_v3()
    world.offline()
    with pytest.raises(models.NotDownloaded, match="thai-pathumma"):
        world.go(text_model="thai-pathumma")
    assert not world.passes


@pytest.mark.parametrize("model,beam", [("small", None), ("large-v3", 5), ("large", 5)])
def test_a_model_named_by_hand_is_kept_and_the_line_names_it(world, model, beam):
    world.offline()
    r = world.go(accurate=True, model=model)
    used = models.ALIASES.get(model, model)
    assert r["model"] == model and world.passes[0][2] == beam and f"using {used}," in r["accurate_note"]


@pytest.mark.parametrize("kw", [dict(lang="ja", accurate=True), dict(accurate=False), dict(accurate=True, translate=True)],
                         ids=["language-without-fine-tune", "not-accurate", "translate"])
def test_nothing_else_downloads_a_fine_tune_or_says_anything(world, kw):
    have_large_v3()
    r = world.go(**kw)
    assert "accurate_note" not in r and not asked(world)


def test_a_folder_tries_a_failed_download_once(world):
    have_large_v3()
    (world.tmp / "b.wav").write_bytes(b"x")
    world.server.plan = [503]
    done = api.transcribe_many([world.audio, world.tmp / "b.wav"], accurate=True, lang="th", formats=["srt"],
                               log=lambda s: None)
    assert done["succeeded"] == 2 and all("could not be downloaded" in f["accurate_note"] for f in done["files"])
    assert len(world.server.asked) == download.ATTEMPTS, "the second file did not wait through the retries again"
    world.server.plan = ["ok"]                            # a later batch tries again
    done = api.transcribe_many([world.audio], accurate=True, lang="th", formats=["srt"], log=lambda s: None)
    assert "accurate_note" not in done["files"][0]


def test_a_folder_that_cannot_get_the_model_reports_every_file(world):
    (world.tmp / "b.wav").write_bytes(b"x")
    world.offline()
    done = api.transcribe_many([world.audio, world.tmp / "b.wav"], accurate=True, lang="th", formats=["srt"],
                               log=lambda s: None)
    assert done["failed"] == 2 and all("thai-pathumma" in f["error"] for f in done["files"])


# ------------------------------------------------------------------------------------- what the app and AI apps hear

def events(capsys):
    return [json.loads(line) for line in capsys.readouterr().out.splitlines() if line.startswith("{")]


def test_the_desktop_app_gets_the_note_in_the_done_event_and_the_download_line_is_not_on_stdout(world, capsys):
    have_large_v3()
    del world.server.files[file_of("thai-pathumma")]
    cli.main([str(world.audio), "-l", "th", "--accurate", "--progress-json"])
    out = capsys.readouterr().out
    got = [json.loads(line) for line in out.splitlines()]                  # every stdout line is an event
    done = next(e for e in got if e["event"] == "done")
    assert "could not be downloaded" in done["accurate_note"]
    assert sum(e["event"] == "log" and e["message"] == done["accurate_note"] for e in got) <= 1


def test_the_desktop_app_gets_an_error_event_when_the_download_cannot_happen(world, capsys):
    world.offline()
    with pytest.raises(SystemExit) as e:
        cli.main([str(world.audio), "-l", "th", "--accurate", "--progress-json"])
    assert e.value.code == 1
    error = events(capsys)[-1]
    assert error["event"] == "error" and "thai-pathumma" in error["message"] and "internet" in error["message"]


@pytest.mark.parametrize("converter", [False, True])
def test_models_json_names_the_fine_tunes_and_what_is_left_to_download(world, monkeypatch, converter):
    if converter:
        monkeypatch.setattr(models, "convert_finetune", lambda *a: pytest.fail("a question must not convert"))
    r = ram.report(None)
    assert r["accurate"] == {**models.ACCURATE, "*": "large-v3"}
    assert r["accurate_download"] == {"th": "1.7 GB", "hi": "1.7 GB", "*": "3.1 GB"}
    models.path_for("hindi-vasista").write_bytes(b"x")
    have_large_v3()
    assert ram.report(None)["accurate_download"] == {"th": "1.7 GB"}
    assert not asked(world), "a question downloads nothing"


def test_the_ram_rule_judges_the_fine_tune_accurate_mode_will_use(world):
    little = {"total_mb": 8192, "available_mb": 2000}
    r = ram.report(little)
    warning = next(m["warning"] for m in r["models"] if m["name"] == r["accurate"]["th"])
    assert "thai-pathumma needs about 3.1 GB" in warning


def test_plain_models_says_which_fine_tunes_are_ready_made(capsys, monkeypatch):
    monkeypatch.setattr(ram, "detect", lambda: None)
    cli.main(["models"])
    lines = {line.split()[0]: line for line in capsys.readouterr().out.splitlines() if line.startswith("  ")}
    assert all("(1.7 GB ready-made download)" in lines[name] for name in TUNES)
    assert "needs babelscribe[finetune]" in lines["vietnamese-toantam"]


def test_an_ai_app_is_told_over_mcp(world):
    pytest.importorskip("mcp.server.mcpserver")
    import anyio

    from babelscribe import mcp_server
    srv = mcp_server.build()

    def call(tool, args):
        return json.dumps(anyio.run(srv.call_tool, tool, args), default=lambda o: getattr(o, "__dict__", str(o)),
                          ensure_ascii=False)
    listed = call("list_languages_and_models", {})
    assert "thai-pathumma" in listed and "the first accurate run downloads thai-pathumma (1.7 GB)" in listed
    have_large_v3()
    world.server.plan = [503]
    assert "could not be downloaded" in call("transcribe", {"file_path": str(world.audio), "language": "th",
                                                            "accurate": True})
    assert "could not be downloaded" in call("transcribe_folder", {"folder": str(world.tmp), "language": "th",
                                                                   "accurate": True})
    models.path_for("large-v3").unlink()
    with pytest.raises(Exception, match="turn accurate mode off"):
        anyio.run(srv.call_tool, "transcribe", {"file_path": str(world.audio), "language": "th", "accurate": True})
    world.server.plan = ["ok"]
    models.ensure("thai-pathumma")
    assert "downloads thai-pathumma" not in call("list_languages_and_models", {})


# --------------------------------------------------------------------------------------------------------- the pins

def real_pins():
    return {n: ft["prebuilt"] for n, ft in models.FINETUNES.items() if "prebuilt" in ft}


def test_every_accurate_model_is_a_ready_made_download():
    pins = real_pins()
    assert sorted(pins) == sorted(TUNES) and set(models.ACCURATE.values()) <= set(pins)
    assert all(len(v) == 64 and int(v, 16) >= 0 for v in pins.values()) and len(set(pins.values())) == len(pins)
    assert models.PREBUILT.startswith("https://github.com/phonology024/babelscribe/releases/download/models-1/")


def test_the_licence_notice_covers_every_ready_made_file():
    """Apache-2.0: the licence, the authors and what was changed travel with the files; the docs lead to all three."""
    root = models.Path(__file__).resolve().parent.parent
    notice = (root / "docs" / "model-notices.md").read_text(encoding="utf-8")
    for name, sha in real_pins().items():
        ft = models.FINETUNES[name]
        assert file_of(name) in notice and sha in notice and ft["repo"] in notice and ft["revision"] in notice
    assert "convert-h5-to-ggml.py" in notice and "q8_0" in notice and "licenses/Apache-2.0.txt" in notice
    licence = (root / "docs" / "licenses" / "Apache-2.0.txt").read_text(encoding="utf-8")
    assert "Apache License" in licence and "4. Redistribution." in licence and "END OF TERMS AND CONDITIONS" in licence
    assert models.NOTICES.endswith("/docs/model-notices.md")
    for page in ("README.md", "docs/usage.md", "docs/privacy.md", "desktop/THIRD-PARTY-NOTICES.md",
                 "packaging/standalone/THIRD-PARTY.txt"):
        assert "model-notices.md" in (root / page).read_text(encoding="utf-8"), page


def test_the_pinned_digests_are_the_ones_the_release_lists():
    from test_finetune_pins import fetched
    listed = fetched("https://api.github.com/repos/phonology024/babelscribe/releases/tags/models-1")
    assets = {a["name"]: a for a in json.loads(listed)["assets"]}
    for name, sha in real_pins().items():
        asset = assets[file_of(name)]
        assert asset["digest"] == f"sha256:{sha}", name
        assert 1.6e9 < asset["size"] < 1.75e9, "models.PREBUILT_SIZE says 1.7 GB"
