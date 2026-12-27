# babelscribe in Docker

For servers, NAS boxes and anything else where installing Python, ffmpeg and a whisper.cpp build is a chore.

## Get it

```bash
docker pull ghcr.io/phonology024/babelscribe        # CPU
```

`ghcr.io/phonology024/babelscribe:<version>` and `:latest` are public. `.github/workflows/docker.yml` builds each from
its version tag and checks that it transcribes a file before it is pushed. With the published image, write
`ghcr.io/phonology024/babelscribe` where the commands below say `babelscribe`.

Or build it from a checkout (about a minute):

```bash
git clone https://github.com/phonology024/babelscribe && cd babelscribe
docker build -t babelscribe -f docker/Dockerfile .
```

An image built this way is the version you cloned. The build downloads the `whisper-cli` release asset and fails if
this platform has none, so a broken image never gets built. It builds for the computer you build it on: linux/amd64, or
linux/arm64 (Raspberry Pi 5, ARM servers, Docker on Apple Silicon). Images published after 0.6.2 hold both, and
`docker run` takes the one for your computer; older ones are linux/amd64 only.

## Use it

Subtitles are written next to the input, so mount the folder that holds your media:

```bash
docker run --rm \
  -v "$PWD:/media" \
  -v babelscribe-models:/models \
  babelscribe talk.mp4
```

That writes `talk.srt` and `talk.json` into the folder you ran it from.

Other languages, fewer errors, more formats — every CLI flag works:

```bash
docker run --rm -v "$PWD:/media" -v babelscribe-models:/models \
  babelscribe talk.mp4 -l th --accurate -f srt,vtt,txt
```

Or drop into a shell for a batch of files:

```bash
docker run --rm -it -v "$PWD:/media" -v babelscribe-models:/models --entrypoint sh babelscribe
# babelscribe one.mp4 -f srt; babelscribe two.mp4 -f srt
```

## The two volumes, and why there are two

| Mount | Holds | Why mount it |
|---|---|---|
| `/models` | the speech models (1.6 GB for turbo) | otherwise every `--rm` run downloads them again |
| `/media` | your files | this is where output is written; the working directory |

`whisper-cli` itself is baked into the image, not the volume; so is the program for `--speakers`.

## GPU (AMD and Intel, Linux)

The default image is **CPU**: it runs anywhere. The Vulkan image holds Mesa's drivers for AMD and Intel cards; give the
container the card with `--device /dev/dri`:

```bash
docker run --rm --device /dev/dri \
  -v "$PWD:/media" -v babelscribe-models:/models ghcr.io/phonology024/babelscribe:vulkan talk.mp4
docker run --rm --device /dev/dri -v babelscribe-models:/models \
  ghcr.io/phonology024/babelscribe:vulkan devices        # your card should be listed as a vulkan device
```

`:vulkan` and `:<version>-vulkan` are published from the first version tag after 0.6.2, and until then, or to build it
yourself:

```bash
docker build --build-arg BABELSCRIBE_FLAVOR=vulkan -t babelscribe:vulkan -f docker/Dockerfile .
```

linux/amd64 only (there is no arm64 Vulkan build). With no card passed through it works on the CPU. It is tested without a GPU, through Vulkan on Mesa's
software device (`.github/workflows/docker-vulkan.yml`); **nobody has run or timed it on a real card yet**. NVIDIA cards
need NVIDIA's own driver files inside the container, which this image does not set up.
