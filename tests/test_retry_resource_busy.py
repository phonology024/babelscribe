"""The retry around making the .dmg: only macOS' "Resource busy", only twice; everything else stays a failure."""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent.parent / "desktop" / "scripts" / "retry_resource_busy.sh"
BUSY = ("Error failed to bundle project: error running bundle_dmg.sh: `failed to run bundle_dmg.sh: "
        "hdiutil: create failed - Resource busy`")           # as the Intel Mac job printed it on a release tag

pytestmark = pytest.mark.skipif(os.name == "nt" or not shutil.which("bash"), reason="runs on the Macs: needs a POSIX bash")


def run(tmp_path, outcomes):
    """A stand-in build that, run after run, prints outcomes[i][0] (to stderr) and exits with outcomes[i][1]."""
    fake = tmp_path / "fake.sh"
    lines = ["#!/usr/bin/env bash", f'n=$(cat "{tmp_path}/n" 2>/dev/null || echo 0); echo $((n+1)) > "{tmp_path}/n"',
             'echo "args: $*"', "case $n in"]
    for i, (said, code) in enumerate(outcomes):
        (tmp_path / f"said{i}").write_text(said + "\n", encoding="utf-8")
        lines.append(f'  {i}) cat "{tmp_path}/said{i}" >&2; exit {code} ;;')
    lines += ['  *) echo "ran too often"; exit 99 ;;', "esac"]
    fake.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))      # LF on every system, and Python 3.9 can
    p = subprocess.run(["bash", str(SCRIPT), "bash", str(fake), "build", "--config", '{"a": "b c"}'], capture_output=True,
                       text=True, env={**os.environ, "RETRY_WAIT": "0"}, timeout=60)
    return p.returncode, p.stdout + p.stderr, int((tmp_path / "n").read_text())


def test_a_build_that_works_runs_once_with_its_arguments_untouched(tmp_path):
    code, out, runs = run(tmp_path, [("fine", 0)])
    assert (code, runs) == (0, 1) and 'args: build --config {"a": "b c"}' in out and "::warning::" not in out


def test_busy_is_tried_again_and_can_succeed(tmp_path):
    code, out, runs = run(tmp_path, [(BUSY, 1), (BUSY, 1), ("fine", 0)])
    assert (code, runs) == (0, 3) and out.count("::warning::") == 2


def test_still_busy_after_two_retries_is_a_failure(tmp_path):
    code, out, runs = run(tmp_path, [(BUSY, 7), (BUSY, 7), (BUSY, 7)])
    assert (code, runs) == (7, 3) and out.count("::warning::") == 2


@pytest.mark.parametrize("said", ["error[E0425]: cannot find value", "hdiutil: create failed - No space left on device",
                                  "the file is Resource busy", "codesign: Resource busy"])
def test_any_other_failure_is_not_retried(tmp_path, said):
    code, out, runs = run(tmp_path, [(said, 3)])
    assert (code, runs) == (3, 1) and said in out and "::warning::" not in out


def test_another_failure_after_a_busy_one_stops_there(tmp_path):
    """Each attempt is judged by its own output: an earlier "busy" does not excuse a later, different error."""
    code, _, runs = run(tmp_path, [(BUSY, 1), ("error: something else", 2)])
    assert (code, runs) == (2, 2)
