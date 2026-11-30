# conda-forge recipe

[`recipe.yaml`](recipe.yaml) is a `noarch: python` recipe in the format `rattler-build` reads, built from the source
package on PyPI. **babelscribe is not on conda-forge**: this recipe has not been submitted.

- Everything it needs at run time is already on conda-forge (`ffmpeg`, `imageio-ffmpeg`, `mcp`, `anyio`).
- `python_min` is conda-forge's own setting for `noarch: python` recipes. It is not defined in the recipe; CI passes
  3.10, which the MCP server needs in any case.
- `whisper-cli` is not packaged: as with pip, babelscribe downloads its own checked build on first use.

`.github/workflows/conda.yml` builds the recipe with `rattler-build` on Linux, macOS and Windows, installs the package
it made into a new environment, and transcribes a real file with it.

`tools/release.py` keeps it current: the version bump rewrites the version, and `--after-pypi` writes the new source
package's sha256 (RELEASING.md, step 7).

To try it:

```bash
conda create -n rb -c conda-forge rattler-build
conda run -n rb rattler-build build --recipe packaging/conda-forge/recipe.yaml \
  --variant-config packaging/conda-forge/ci-variants.yaml -c conda-forge --output-dir conda-out
conda create -n bs -c ./conda-out -c conda-forge babelscribe
```

`ci-variants.yaml` stands in for the settings conda-forge supplies itself; it is not part of the recipe.
