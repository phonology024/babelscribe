# Languages

Back to the [README](../README.md).

All 99 languages Whisper was trained on, auto-detected or forced with `-l`:
af am ar as az ba be bg bn bo br bs ca cs cy da de el en es et eu fa fi fo fr gl gu ha haw he hi hr ht hu hy id is it ja jw ka kk km kn ko la lb ln lo lt lv mg mi mk ml mn mr ms mt my ne nl nn no oc pa pl ps pt ro ru sa sd si sk sl sn so sq sr su sv sw ta te tg th tk tl tr tt uk ur uz vi yi yo yue zh

Accuracy follows Whisper's own training data: excellent for high-resource languages (English, Spanish, Japanese, …),
weaker for low-resource ones. That is what hybrid mode is for — a community fine-tune for one language can be plugged in
with one line in `babelscribe/models.py` (Thai and Hindi so far). PRs adding fine-tunes for other
languages are the most valuable contribution.

The Thai and Hindi fine-tunes are downloaded ready to use (1.7 GB each) the first time `--accurate` needs one, and checked against a pinned SHA-256: there is nothing extra to install, also in the desktop app and the Claude Desktop bundle. When the download is not possible but large-v3 can be used (it is already on your computer, or the file is gone from the server), `--accurate` uses large-v3, which is less accurate for those two, and says so; otherwise it stops, and the next run continues the download. A model you converted with an earlier version is used as it is. Authors, changes and licence (Apache-2.0): [model credits and licences](model-notices.md).

## Add a language fine-tune
Add one entry to `FINETUNES` in `babelscribe/models.py` (Hugging Face repo, the full commit id of the version you tested as
`revision`, the one `weights` file to download, language code, whether it needs beam search) and open a PR. Only that commit is downloaded: some weights are
pickle files, which can run code when they are loaded. A fine-tune added this way is converted on the user's computer. Offering a ready-made file for it (a
`prebuilt` checksum) is a separate step: the file has to be published first, and its licence has to allow that.
