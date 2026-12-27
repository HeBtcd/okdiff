<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg">
  <img alt="okdiff" src="assets/hero-dark.svg" width="100%">
</picture>

# okdiff

[English](README.md) / [简体中文](README.zh-CN.md)

零依赖 Zig 0.17 SIMD PNG 差分 CLI：Oklab deltaE、YIQ 度量、运动轨迹累积、JSON/`f32` 输出与 stdio `--server`。

* 单对或目录 PNG 对比，支持 Oklab / `--metric yiq`、`--crop`、`--ignore`、`--aa`
* 输出二值遮罩、叠加图、差值图、`f32` `--delta-bin` 与 `--json` 计数（退出码 `0` / `2`）
* `--trace` 时序累积（`activePixels`、`reversalPixels`），支持 stdio `--server`

| 基准图 | 修改后 | Oklab 差异图，阈值 `-t 0.08` |
| --- | --- | --- |
| <img src="assets/demo-1-base.png" width="225" alt="A"> | <img src="assets/demo-1-comp.png" width="225" alt="B"> | <img src="assets/demo-1-oklab.png" width="225" alt="Oklab"> |

## 快速开始

Zig 0.17（绑定：Node.js 22.18+ 或 Python 3.10+）：

```sh
zig build -Doptimize=ReleaseFast && zig build test -Doptimize=ReleaseFast
./zig-out/bin/okdiff assets/demo-1-base.png assets/demo-1-comp.png diff.png --json
./zig-out/bin/okdiff --trace frames trail.png --json
```

[选项](src/cli.zig) · [TS](bindings/okdiff.ts) · [Python](bindings/okdiff.py) · [契约](skills/okdiff/SKILL.md) · [MIT](LICENSE)
