<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg">
    <img alt="okdiff, SIMD Oklab pixel measurement" src="assets/hero-light.svg" width="880">
  </picture>
</p>

# okdiff

`okdiff` is a zero-dependency Zig 0.17 SIMD PNG pixel-measurement CLI built for AI agents and visual regression pipelines. It uses Björn Ottosson's [`Oklab`](https://bottosson.github.io/posts/oklab/) Euclidean `deltaE` by default (`--metric oklab`) alongside [`odiff`](https://github.com/dmtrKovalenko/odiff)-compatible YIQ (`--metric yiq`, `35215 * t^2`), and emits raw counts, `--delta-map` PNGs, and little-endian `f32` `--delta-bin` fields.

| `base` | `comp` | `--metric yiq -t 0.08` | `--metric oklab -t 0.08` | `--delta-map=5.0` |
|:---:|:---:|:---:|:---:|:---:|
| <img src="assets/demo-1-base.png" width="168" alt="night base"> | <img src="assets/demo-1-comp.png" width="168" alt="night comp"> | <img src="assets/demo-1-yiq.png" width="168" alt="night yiq"> | <img src="assets/demo-1-oklab.png" width="168" alt="night oklab"> | <img src="assets/demo-1-delta.png" width="168" alt="night delta"> |
| <img src="assets/demo-2-base.png" width="168" alt="day base"> | <img src="assets/demo-2-comp.png" width="168" alt="day comp"> | <img src="assets/demo-2-yiq.png" width="168" alt="day yiq"> | <img src="assets/demo-2-oklab.png" width="168" alt="day oklab"> | <img src="assets/demo-2-delta.png" width="168" alt="day delta"> |

## Agent contract

- Exit `0` after measurement even when pixels differ; exit `2` only on usage, I/O, or PNG decode errors. Callers decide verdicts from the emitted counts.
- Pass `--json` for structured single-pair or directory (`--diff-dir`) stats, `--delta-bin <path>` for raw little-endian `f32` delta maps (`u32 w, h` header, `NaN` where unmeasured), or `--server` for stdio NDJSON (`{"base":...,"comp":...}`, `{"command":"close"}`).
- Non-interlaced PNGs (`0/2/3/4/6`, up to 16-bit high byte) alpha-blend onto `#ffffff` before diffing. Run `okdiff --help` for the full CLI surface.

## Build and bindings

Requires Zig 0.17. Root [package.json](package.json) and [pyproject.toml](pyproject.toml) expose pass-through TypeScript and Python stdio/CLI transports ([`bindings/`](bindings)) over `--json`, `--delta-bin`, and `--server`:

```sh
zig build -Doptimize=ReleaseFast
zig build test
./zig-out/bin/okdiff assets/demo-2-base.png assets/demo-2-comp.png --no-diff-image -t 0.08 --json
# {"stem":"assets/demo-2-base.png","base":{"w":480,"h":320},"comp":{"w":480,"h":320},"identical":151810,"nonidentical":1790,"threshold":0.08,"overThreshold":1790}
npm test  # TS: import { compare, OkdiffServer } from "okdiff"
pytest    # Py: from okdiff import compare, OkdiffServer
```

[MIT](LICENSE) · Demo photos adapted from Abq doghouse and Dog house sign LCCN2017709839 (Public domain).
