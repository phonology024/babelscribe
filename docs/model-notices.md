# Model credits and licences

babelscribe's accurate mode for Thai and Hindi uses community Whisper fine-tunes. babelscribe downloads them ready to
use, converted for whisper.cpp, from this project's
[`models-1` pre-release](https://github.com/phonology024/babelscribe/releases/tag/models-1). All credit for the models
belongs to their authors. Each file stays under its original licence, the **Apache License 2.0**
([full text](licenses/Apache-2.0.txt), also at <https://www.apache.org/licenses/LICENSE-2.0>), not under babelscribe's
MIT licence.

| File | Original model (the exact commit) | Authors | Licence |
|---|---|---|---|
| `ggml-thai-pathumma-q8_0.bin` | [nectec/Pathumma-whisper-th-large-v3](https://huggingface.co/nectec/Pathumma-whisper-th-large-v3/tree/6d5e4f2fc7fc2c05447b3626dd346b1793682eb9) | NECTEC | Apache-2.0 |
| `ggml-thai-thonburian-q8_0.bin` | [biodatlab/whisper-th-large-v3-combined](https://huggingface.co/biodatlab/whisper-th-large-v3-combined/tree/ba7197f618400e41b4826c18b2f48e0bc45ed3ca) | biodatlab (Thonburian Whisper) | Apache-2.0 |
| `ggml-hindi-vasista-q8_0.bin` | [vasista22/whisper-hindi-large-v2](https://huggingface.co/vasista22/whisper-hindi-large-v2/tree/f98540cee2b8cba5b3f7d1b123608dda0a5f5a95) | vasista22 (Speech Lab, IIT Madras) | Apache-2.0 |

Each of these repositories declared Apache-2.0 in its model card at that commit; none of them has a separate `NOTICE`
file.

## What was changed

(Apache-2.0, section 4(b).) The files are **modified** versions of the original weights:

- converted from Hugging Face Transformers weights to whisper.cpp's ggml format with whisper.cpp's
  `convert-h5-to-ggml.py` (weights stored as bf16 are loaded as float32);
- quantized to `q8_0` with `whisper-quantize`.

There was no retraining and no fine-tuning. The tokenizer and audio filter files used by the conversion come from
[openai/whisper](https://github.com/openai/whisper) (MIT).

## Checking a file

babelscribe downloads a file only to the exact SHA-256 below, and installs nothing that does not match. The same list
is `SHA256SUMS.txt` on the release.

| File | SHA-256 |
|---|---|
| `ggml-thai-pathumma-q8_0.bin` | `6629caba70c3c20d2a712c2b7a3163d0586d33985a32a09937367a7aad88e1c0` |
| `ggml-thai-thonburian-q8_0.bin` | `a6a149bd28cfd240d3e7cb54253081f76ea360c169abf85cae3f13d179c35464` |
| `ggml-hindi-vasista-q8_0.bin` | `33e00f8b8bd4f137f663a3a8da895de34c71e98da245ba4d55292949d310a27b` |

## Other models

- Speaker labels (`--speakers`) use two models and a program, downloaded unmodified from the
  [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) releases and checked against a pinned SHA-256: the segmentation
  model `pyannote-segmentation-3-0` by [pyannote](https://github.com/pyannote/pyannote-audio) (MIT, © 2022 CNRS), the
  voice-print model CAM++ by [3D-Speaker](https://github.com/modelscope/3D-Speaker) (Apache-2.0), and sherpa-onnx itself
  (Apache-2.0) with [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT).
- The general Whisper models (`turbo`, `large-v3` and the smaller ones) are OpenAI's Whisper (MIT), downloaded from
  [ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp) on Hugging Face.
- The Vietnamese fine-tune, [toantam1290/whisper-large-v3-vietnamese](https://huggingface.co/toantam1290/whisper-large-v3-vietnamese)
  (Apache-2.0), is not redistributed: it is converted on your computer from its own repository, which needs
  `pip install "babelscribe[finetune]"`.
