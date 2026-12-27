# Speaker labels: how they are made and how good they are

`--speakers` writes who spoke when: `Speaker 1:`, `Speaker 2:`, ... How to use it: [usage.md](usage.md#who-spoke-when).
This page has the choices behind it and the measurements ([#9](https://github.com/phonology024/babelscribe/issues/9),
[#51](https://github.com/phonology024/babelscribe/issues/51)).

**In short:** on 23 recordings that were not used to set any number (4.6 hours: interviews, news and talk shows, meetings),
**93% of the words** got the right speaker, and 8.3% of the speaking time the wrong one. The **number** of people was
exactly right in only 5 of the 23; on average it was off by 1.7. So: good for reading and searching a conversation, not
for quoting someone without listening.

## How it works

1. A ready-made program, [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 2.0.4, finds the turns on the CPU, the same
   on every computer, whatever its GPU. pyannote's segmentation model 3.0 marks where voices change; 3D-Speaker's CAM++
   model turns each stretch into a voice print; prints that are close enough count as one person. babelscribe downloads the
   program and the two models the first time (about 65 MB) and checks them against pinned SHA-256 sums.
2. Whisper's words are given to whoever speaks at that moment. A segment in which the speaker changes is cut there. Word
   times are a few tenths of a second off, so a change moves to the end of a sentence when one is within 4 words and 1.5
   seconds: on 11 clips, changes at the end of a sentence went from 60 of 162 to 107 of 160, with the same share of words
   right.
3. Speakers are numbered in the order they first speak. `convert --speaker-names` puts names in.

With accurate mode's Thai and Hindi fine-tunes there are no word times, so there each line goes to whoever speaks most of it.

## Measured on real recordings

Audio: [VoxConverse](https://github.com/joonson/voxconverse) (interviews, news, talk shows) and the
[AMI](https://groups.inf.ed.ac.uk/ami/corpus/) meeting corpus (four people around a table, mixed headset microphones), both
CC BY 4.0, with their own speaker marks. *Wrong speaker* is the share of the speaking time given to someone else, without
any tolerance at the edges. Words were transcribed with the default model (`large-v3-turbo`).

The recordings kept aside. No number here was set on them; an early look at some of them did show that one threshold for
every length counts far too many people, which led to the next section:

| | files | wrong speaker |
|---|---|---|
| up to 5 minutes | 9 | 7.7% |
| 5 to 15 minutes | 6 | 7.2% |
| 17 to 37 minutes | 8 | 8.7% |
| all | 23 | **8.3%** |

It varies a lot from one recording to the next: 0.2% in the best, 25% in the worst (three people counted as nine). Words
were checked on the 15 of them up to 13 minutes, 19,823 words: 93.0% right. Longer than 40 minutes: not measured.

### The threshold has to grow with the length

How different two voices must be to count as two people is the one setting that matters. An earlier version of this page
recommended 0.4, from three synthetic voices. On real recordings that is far too low, and no single number works: the longer
someone talks, the more their own voice varies.

| meeting of 4 people | 0.65 | 0.75 | 0.85 | 0.95 |
|---|---|---|---|---|
| 14 min | 11 found | 7 | 5 | 4 |
| 25 min | 12 | 8 | 5 | 4 |
| 39 min | 12 | 8 | 5 | 4 |

Clips under 5 minutes are best at 0.65 (0.6 and 0.7: slightly worse; 0.8: twice as many errors). So babelscribe uses 0.65 up
to 5 minutes and 0.1 more each time the length doubles, 1.0 at most. On the recordings kept aside, that took the wrong
speaker from 15.7% (0.65 for everything) to 8.3%.

### Telling it how many people speak

Asked for exactly N speakers, the program often gives one to a laugh or a cough and makes one person of two real ones. So
with `--speakers N` babelscribe lets it find the speakers first and keeps the N who speak most; only when it finds fewer does
it ask for N. On the recordings kept aside:

| | find out | N, asked plainly | `--speakers N` |
|---|---|---|---|
| 2 to 4 people (7 files), wrong speaker | 10.2% | 13.6% | **7.4%** |
| 2 to 4 people, words right | 81.4% | 94.5% | 90.8% |
| 5 or more (16 files), wrong speaker | **6.9%** | 7.6% | 7.9% |

(One of the seven has a single speaker.) So: say the number when it is small, leave it out for a larger group.

### Speed

On a Ryzen CPU with 4 threads: 4.8 s for 3 minutes, 33 s for 20 minutes, so about 35 times faster than real time. It moves
its 10 second window by a quarter instead of a tenth, which takes half the time and was no less accurate.

### Models compared

16 clips, 52 minutes, wrong speaker at each model's best threshold:

| voice print model | wrong speaker, shows | wrong speaker, meetings |
|---|---|---|
| **CAM++ (3D-Speaker), 0.65** | 3.3% | 8.1% |
| ResNet34-LM (WeSpeaker), 0.6 | 4.2% | 9.2%, twice as slow |

ERes2Net (3D-Speaker), which this page first recommended, was much slower and at 0.4 found 16 people in a meeting of four.

## What already ships in whisper.cpp, and why neither option is enough

whisper-cli has two relevant flags. Both were tested rather than read about.

### `-di` — stereo channel diarization

It does not find voices. It reports which *channel* is louder, which only works if each speaker was recorded on their
own track (a two-mic podcast, a phone call). Measured:

| Input | Correct answer | `-di` output |
|---|---|---|
| Two different voices, one per channel, sequential | speakers A, B | `speaker 0`, `speaker 1` ✅ |
| The **same** voice on both channels, sequential | one speaker | `speaker 0`, `speaker 1` ❌ invents a second speaker |
| The mono file babelscribe actually produces | — | `speaker ?` on every segment ❌ |

The third row is the important one. `transcribe.to_wav16k` converts to `-ac 1` before whisper-cli runs, so the stereo
difference is destroyed and `-di` cannot work at all in the current pipeline. Enabling the flag alone would change
nothing. It would also only ever help the minority of files that were recorded on separate tracks.

### `-tdrz` — tinydiarize

Adds a `speaker_turn_next` boolean to each segment (it does appear in the `-ojf` JSON). Two problems, both measured:

- **It requires a tdrz model.** With `large-v3-turbo` it silently produces `false` on everything. On a 3-voice file with
  three real speaker changes it flagged **0 of 3**. On a 63-second single-speaker file it correctly flagged 0 of 16,
  so it is not wrong so much as always answering "no".
- **No tdrz model is distributed for the models babelscribe uses.** `ggml-small.en-tdrz.bin` returns **404** on
  `huggingface.co/ggerganov/whisper.cpp`, and it is English-only, which is useless for the Thai and Hindi users this
  project targets.

So `-tdrz` would mean maintaining our own converted models, English-only, to get turn *boundaries* rather than speaker
identities. Not worth it.

## Options considered and rejected

| Option | Why not |
|---|---|
| **pyannote.audio** | The reference implementation and the most accurate, but it needs PyTorch (~2 GB), a Hugging Face account and accepting a gated model licence — directly against "no-account" and "keep install small". |
| **WhisperX** | Wraps pyannote, so it inherits both problems, plus it re-runs its own ASR and would duplicate the pipeline. |
| **NeMo** | Same PyTorch weight, plus it is tuned for NVIDIA. |
| **`-di`** | Only works on separate tracks; cannot work on the mono file babelscribe produces. |
| **`-tdrz`** | English-only, no model for the models we ship; silently returns nothing otherwise. |
| **Cloud APIs** | Against the project's whole premise — offline, nothing uploaded. |
