---
name: okdiff
description: Zero-dependency Zig 0.17 SIMD PNG pixel-measurement CLI, stdio NDJSON server, and TypeScript/Python bindings using Ottosson Oklab Euclidean deltaE (default) or odiff-compatible YIQ. Use for image comparison, diff renders, raw f32 delta fields, and visual regression pipelines.
---

# okdiff

Reports measurements only; callers decide verdicts from emitted counts.

## Contract

- Exit `0` when measurement completes (even when pixels differ); exit `2` on usage, I/O, or PNG decode errors (`stderr`).
- Inputs: non-interlaced PNG color types `0`, `2`, `3`, `4`, `6` (1/2/4/8/16-bit high byte), alpha-blended onto `#ffffff`.

## CLI

```sh
zig build -Doptimize=ReleaseFast
okdiff <base.png> <comp.png> [out.png] [options]
okdiff <dirA> <dirB> [--diff-dir <outdir>] [options]
okdiff --server [options]
```

Options: `-t, --threshold <f>` (`> f`, finite `>= 0`), `--metric <oklab|yiq>` (`maxDelta2`: `1.0` vs `35215.0`), `--aa`/`--antialiasing`, `--aa-color <hex>`, `--delta-map[=s]`, `--diff-mask`, `--diff-overlay <f>`, `--diff-color <hex>`, `--no-diff-image`, `--output-diff-lines`, `--output-diff-cols`, `-c, --crop <x1:y1-x2:y2>`, `-i, --ignore <x1:y1-x2:y2,...>`, `--delta-bin <path>`, `--diff-dir <dir>`, `-j, --threads <n>`, `--png-level <1-9>`, `--json`, `--server`, `--`.

## JSON & Server Schemas

- Pair / `--server` response: required `base` (`{w, h}`), `comp` (`{w, h}`), `identical`, `nonidentical` (`stem` in CLI/dir, `requestId` in server); conditional `ignored`, `ignoredDiff`, `threshold`, `overThreshold`, `aaLike`, `overhangBase`, `overhangBaseOpaque`, `overhangComp`, `overhangCompOpaque`, `diffLines`, `diffCols`, `error`.
- Directory (`--json`): `{"pairs": [...], "onlyInA"?: [...], "onlyInB"?: [...]}`.
- `--server` request: `{"requestId"?: int, "command"?: "close"|"exit", "base", "comp", "diff"?, "threshold"?, "metric"?: "oklab"|"yiq", "antialiasing"?, "diffLines"?, "diffCols"?, "diffMask"?, "diffOverlay"?, "diffColor"?, "aaColor"?, "deltaMap"?, "deltaBin"?, "crop"?: {x1,y1,x2,y2}, "ignoreRegions"?: [{x1,y1,x2,y2}]}`.

## Bindings (`bindings/okdiff.ts`, `bindings/okdiff.py`)

Binary resolution: explicit arg, `OKDIFF_BIN`, `<repo>/zig-out/bin/okdiff[.exe]`, `./zig-out/bin/okdiff[.exe]`, `PATH`.
- TS: `compare`, `compareSync`, `compareDir`, `readDeltaBin`, `readDeltaBinSync`, `resolveBinary`, `OkdiffServer`, `OkdiffError`
- Python: `compare`, `compare_dir`, `read_delta_bin`, `resolve_binary`, `OkdiffServer`, `DeltaBin`, `OkdiffError`
