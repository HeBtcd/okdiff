# okdiff

[English](README.md) / [简体中文](README.zh-CN.md)

Zero-dependency Zig 0.17 SIMD CLI that compares PNGs and builds motion trails.

* Compares PNG pairs or dirs via Oklab or YIQ (`--metric yiq`), plus `--crop`, `--ignore`, and `--aa`
* Writes masks, overlays, delta maps, `f32` `--delta-bin` dumps, and `--json` counts (`exit 0` or `2`)
* Builds `--trace` motion trails (`activePixels`, `reversalPixels`) and runs a stdio `--server`

| Baseline | Changed | Oklab at `-t 0.08` |
| --- | --- | --- |
| <img src="assets/demo-1-base.png" width="225" alt="A"> | <img src="assets/demo-1-comp.png" width="225" alt="B"> | <img src="assets/demo-1-oklab.png" width="225" alt="Oklab"> |

## Getting Started

Requires Zig 0.17 (Node.js 22.18+ or Python 3.10+ for bindings):

```sh
zig build -Doptimize=ReleaseFast && zig build test -Doptimize=ReleaseFast
./zig-out/bin/okdiff assets/demo-1-base.png assets/demo-1-comp.png diff.png --json
./zig-out/bin/okdiff --trace frames trail.png --json
```

[Options](src/cli.zig) · [TS](bindings/okdiff.ts) · [Python](bindings/okdiff.py) · [Spec](skills/okdiff/SKILL.md) · [MIT](LICENSE)
