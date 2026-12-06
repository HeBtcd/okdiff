<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg">
    <img alt="okdiff, SIMD Oklab pixel measurement" src="assets/hero-light.svg" width="880">
  </picture>
</p>

# okdiff

Zero-dependency Zig 0.17 SIMD PNG pixel-measurement CLI and stdio NDJSON `--server` using Ottosson `Oklab` Euclidean `deltaE` (default) or `odiff`-compatible `YIQ` (`35215 * t^2`).

| `base` | `comp` | `--metric yiq -t 0.08` | `--metric oklab -t 0.08` | `--delta-map=5.0` |
|:---:|:---:|:---:|:---:|:---:|
| <img src="assets/demo-1-base.png" width="168" alt="night base"> | <img src="assets/demo-1-comp.png" width="168" alt="night comp"> | <img src="assets/demo-1-yiq.png" width="168" alt="night yiq"> | <img src="assets/demo-1-oklab.png" width="168" alt="night oklab"> | <img src="assets/demo-1-delta.png" width="168" alt="night delta"> |
| <img src="assets/demo-2-base.png" width="168" alt="day base"> | <img src="assets/demo-2-comp.png" width="168" alt="day comp"> | <img src="assets/demo-2-yiq.png" width="168" alt="day yiq"> | <img src="assets/demo-2-oklab.png" width="168" alt="day oklab"> | <img src="assets/demo-2-delta.png" width="168" alt="day delta"> |

## Contract

- Exit `0` after measurement (even when pixels differ); exit `2` on usage, I/O, or PNG decode errors.
- Supports non-interlaced PNG color types `0/2/3/4/6` (1/2/4/8/16-bit high byte), alpha-blended onto `#ffffff` before diffing.
- `-c, --crop <x1:y1-x2:y2>` (or `crop: {x1, y1, x2, y2}` in `--server`) uses inclusive 0-based coordinates (`x1 <= x2`, `y1 <= y2`) applied to both images before comparison.
- `--trace <frames_dir> [out.png]` runs streaming SIMD temporal motion-exposure across sorted PNG frames: integrates decayed Oklab step/background-deviation energy into a cyan-to-warm trail PNG, paints repeated sign reversals (`--reversals <n>`) red, amplifies subtle motion via `--gain <f>`, and optionally dumps the `f32` energy field with `--delta-bin`.
- `--json` emits structured counts; `--delta-bin <path>` writes `u32 w, h` LE + `w*h` `f32` LE normalized deltas (`NaN` where ignored or `base` overhangs); `--server` handles stdio NDJSON requests (`{"command":"close"}` to exit).

## Build & Test

Requires Zig 0.17. Bindings: [`bindings/okdiff.ts`](bindings/okdiff.ts), [`bindings/okdiff.py`](bindings/okdiff.py).

```sh
zig build -Doptimize=ReleaseFast
zig build test
node --test bindings/okdiff.test.ts
PYTHONPATH=bindings python -m pytest bindings
```

[MIT](LICENSE)
