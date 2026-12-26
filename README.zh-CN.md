# okdiff

[English](README.md) / [简体中文](README.zh-CN.md)

零依赖 Zig 0.17 SIMD 工具，对比 PNG 像素差异并生成运动轨迹图与 JSON 统计。

* 支持单对或目录 PNG 对比，可选 Oklab / YIQ（`--metric yiq`）、`--crop`、`--ignore` 与 `--aa`
* 输出遮罩、叠加图、差值图、`f32` `--delta-bin` 和 `--json` 计数（成功 `0`，出错 `2`）
* 用 `--trace` 合成运动轨迹图（`activePixels`、`reversalPixels`），支持 stdio `--server`

| 基准图 | 修改后 | Oklab 差异图，阈值 `-t 0.08` |
| --- | --- | --- |
| <img src="assets/demo-1-base.png" width="225" alt="A"> | <img src="assets/demo-1-comp.png" width="225" alt="B"> | <img src="assets/demo-1-oklab.png" width="225" alt="Oklab"> |

## 快速开始

需要 Zig 0.17（绑定测试需 Node.js 22.18+ 或 Python 3.10+）：

```sh
zig build -Doptimize=ReleaseFast && zig build test -Doptimize=ReleaseFast
./zig-out/bin/okdiff assets/demo-1-base.png assets/demo-1-comp.png diff.png --json
./zig-out/bin/okdiff --trace frames trail.png --json
```

[选项](src/cli.zig) · [TS](bindings/okdiff.ts) · [Python](bindings/okdiff.py) · [契约](skills/okdiff/SKILL.md) · [MIT](LICENSE)
