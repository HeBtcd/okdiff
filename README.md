<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg">
    <img alt="okdiff, SIMD Oklab pixel measurement" src="assets/hero-light.svg" width="880">
  </picture>
</p>

# okdiff

`okdiff` is a Zig 0.17 SIMD PNG pixel-measurement CLI with zero runtime dependencies that computes Oklab deltaE or YIQ deltas and outputs raw counts for caller verdicts.

| `base` | `comp` | `--metric yiq -t 0.1` | `--metric oklab -t 0.1` | `--delta-map=2.0` |
|:---:|:---:|:---:|:---:|:---:|
| <img src="assets/demo-1-base.png" width="168" alt="night base"> | <img src="assets/demo-1-comp.png" width="168" alt="night comp"> | <img src="assets/demo-1-yiq.png" width="168" alt="night yiq"> | <img src="assets/demo-1-oklab.png" width="168" alt="night oklab"> | <img src="assets/demo-1-delta.png" width="168" alt="night delta"> |
| <img src="assets/demo-2-base.png" width="168" alt="day base"> | <img src="assets/demo-2-comp.png" width="168" alt="day comp"> | <img src="assets/demo-2-yiq.png" width="168" alt="day yiq"> | <img src="assets/demo-2-oklab.png" width="168" alt="day oklab"> | <img src="assets/demo-2-delta.png" width="168" alt="day delta"> |

## Build and test

Build and test with Zig 0.17.x.

```sh
zig build -Doptimize=ReleaseFast
zig build test
```

The build writes `zig-out/bin/okdiff`.

## Usage

Compare two PNG files:

```sh
okdiff assets/demo-1-base.png assets/demo-1-comp.png diff.png -t 0.1 --aa --aa-color "#ffd400" --diff-overlay 0.65
# assets/demo-1-base.png base=480x320 comp=480x320 identical=149904 nonidentical=3696 overThreshold(t=0.1)=1720 aaLike=56
```

Compare two directories by stem:

```sh
okdiff dirA dirB --diff-dir out --json
```

`okdiff` exits `0` after measurement, even when pixels differ. It exits `2` on usage, file, or decode errors.

## Options

| Option | Effect |
|---|---|
| `-t, --threshold <f>` | Count pixels with delta above `t` in `overThreshold`. Default counts `nonidentical`. |
| `--metric <name>` | Use `oklab` or `yiq`. Default is `oklab`. `yiq` uses the `35215 * t^2` odiff scale. |
| `--aa`, `--antialiasing` | Count antialiased pixels in `aaLike` and keep them in `nonidentical` and `overThreshold`. |
| `--aa-color <hex>` | Paint `aaLike` pixels with a hex color. |
| `--delta-map[=s]` | Write normalized grayscale deltas scaled by `s` to the output PNG. Default is `1.0`. |
| `--delta-bin <path>` | Write `u32` width, `u32` height, and `w * h` little-endian `f32` deltas with `NaN` when unmeasured. Directory mode writes `<stem>.delta` files in `<path>`. |
| `--diff-mask` | Draw counted pixels on a transparent background. |
| `--diff-overlay [f]` | Draw counted pixels over grayscale `base` faded to white by `f`. Default is `0.5`. |
| `--diff-color <hex>` | Set counted-pixel hex color. Default is `#ff0000`. |
| `--no-diff-image` | Omit the output PNG. |
| `--output-diff-lines` | Output row indices of counted pixels as `diffLines`. |
| `--output-diff-cols` | Output column indices of counted pixels as `diffCols`. |
| `-i, --ignore <regions>` | Exclude inclusive comma-separated `x1:y1-x2:y2` rectangles in `base` coordinates. |
| `--diff-dir <dir>` | Write one diff PNG per matched stem in directory mode. |
| `-j, --threads <n>` | Set worker threads. Default matches CPU count. |
| `--png-level <1-9>` | Set PNG zlib compression level. Default is `1`. |
| `--json` | Format output as JSON. |
| `--server` | Read JSON lines from stdin and write one JSON response per line. |
| `-h, --help`, `--version` | Print usage or `okdiff 1.0.0`. |

## Measurement rules

In the overlap rectangle, `identical`, `nonidentical`, and overlap pixels in `ignored` partition the overlap area. `ignoredDiff` counts byte-differing overlap pixels inside `ignored`.

`overhangBase` and `overhangComp` count one-sided pixels. `overhangBaseOpaque` and `overhangCompOpaque` count nonzero-alpha overhang pixels.

`okdiff` blends transparent channels onto white before comparison. It decodes non-interlaced PNG color types `0`, `2`, `3`, `4`, and `6` at bit depths `1`, `2`, `4`, `8`, and `16` with `tRNS` transparency. It reads the high byte of 16-bit channels.

## Contributing

`okdiff` uses [Semantic Versioning](https://semver.org/) from `1.0.0`. Open an issue or pull request after `zig build test` passes.

## License

[MIT](LICENSE). Demo photographs are adapted from Abq doghouse and Dog house sign LCCN2017709839 on Wikimedia Commons under Public domain.
