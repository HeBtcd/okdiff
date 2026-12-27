<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg">
  <img alt="okdiff" src="assets/hero-dark.svg" width="100%">
</picture>

# okdiff

[English](README.md) / [简体中文](README.zh-CN.md)

Zero-dependency Zig 0.17 SIMD PNG diff CLI: Oklab deltaE, YIQ metric, motion-trail accumulation, JSON/`f32` output, and stdio `--server`.

* Pair/directory PNG diff with Oklab or `--metric yiq`, `--crop`, `--ignore`, and `--aa`
* Outputs binary masks, overlays, delta maps, `f32` `--delta-bin`, and `--json` counts (`exit 0` / `2`)
* `--trace` temporal accumulation (`activePixels`, `reversalPixels`); stdio `--server`

| Baseline | Changed | Oklab at `-t 0.08` |
| --- | --- | --- |
| <img src="assets/demo-1-base.png" width="225" alt="A"> | <img src="assets/demo-1-comp.png" width="225" alt="B"> | <img src="assets/demo-1-oklab.png" width="225" alt="Oklab"> |

## Getting Started

Zig 0.17 (bindings: Node.js 22.18+ or Python 3.10+):

```sh
zig build -Doptimize=ReleaseFast && zig build test -Doptimize=ReleaseFast
./zig-out/bin/okdiff assets/demo-1-base.png assets/demo-1-comp.png diff.png --json
./zig-out/bin/okdiff --trace frames trail.png --json
```

[Options](src/cli.zig) · [TS](bindings/okdiff.ts) · [Python](bindings/okdiff.py) · [Spec](skills/okdiff/SKILL.md) · [MIT](LICENSE)
