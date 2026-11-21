from __future__ import annotations

from pathlib import Path
import shutil
import pytest

from okdiff import (
    OkdiffError,
    OkdiffServer,
    compare,
    compare_dir,
    read_delta_bin,
    resolve_binary,
)

ROOT = Path(__file__).resolve().parents[1]
D1_BASE = ROOT / "assets" / "demo-1-base.png"
D1_COMP = ROOT / "assets" / "demo-1-comp.png"
D2_BASE = ROOT / "assets" / "demo-2-base.png"
D2_COMP = ROOT / "assets" / "demo-2-comp.png"


def test_resolve_binary() -> None:
    assert resolve_binary().endswith(("okdiff", "okdiff.exe"))


def test_compare_oklab_vs_yiq_and_raw_paths() -> None:
    ok1 = compare(D1_BASE, D1_COMP, ["-t", "0.08", "--metric", "oklab"])
    yq1 = compare(D1_BASE, D1_COMP, ["-t", "0.08", "--metric", "yiq"])
    assert ok1["identical"] == 151812
    assert ok1["nonidentical"] == 1788
    assert ok1["overThreshold"] == 0
    assert yq1["overThreshold"] == 1788

    ok2 = compare(D2_BASE, D2_COMP, ["-t", "0.08", "--metric", "oklab"])
    assert ok2["identical"] == 151810
    assert ok2["nonidentical"] == 1790
    assert ok2["overThreshold"] == 1790


def test_delta_bin_and_diff_image(tmp_path: Path) -> None:
    bin_path = tmp_path / "out.delta"
    out_png = tmp_path / "diff.png"
    rep = compare(
        D2_BASE,
        D2_COMP,
        [str(out_png), "-t", "0.08", "--diff-overlay", "0.5", "--output-diff-lines", "--delta-bin", str(bin_path)],
    )
    assert rep["overThreshold"] == 1790
    assert len(rep["diffLines"]) > 0
    assert out_png.is_file()

    delta = read_delta_bin(bin_path)
    assert delta.width == 480 and delta.height == 320
    assert sum(1 for v in delta.values if v > 0.08) == 1790
    assert delta.at(0, 0) == 0.0


def test_compare_dir_with_and_without_output(tmp_path: Path) -> None:
    dir_a, dir_b, out_dir = tmp_path / "a", tmp_path / "b", tmp_path / "out"
    dir_a.mkdir()
    dir_b.mkdir()
    shutil.copy2(D1_BASE, dir_a / "night.png")
    shutil.copy2(D1_COMP, dir_b / "night.png")
    shutil.copy2(D2_BASE, dir_a / "day.png")
    shutil.copy2(D2_COMP, dir_b / "day.png")
    shutil.copy2(D2_BASE, dir_b / "extra_b.png")

    report = compare_dir(dir_a, dir_b, [
        "--diff-dir", str(out_dir), "-t", "0.08", "--metric", "oklab",
        "--output-diff-lines", "--output-diff-cols", "-j", "1",
    ])
    by_stem = {p["stem"]: p for p in report["pairs"]}
    assert by_stem["night"]["overThreshold"] == 0
    assert by_stem["day"]["overThreshold"] == 1790
    assert by_stem["day"]["diffLines"] and by_stem["day"]["diffCols"]
    assert report["onlyInB"] == ["extra_b"]
    assert (out_dir / "night.png").is_file() and (out_dir / "day.png").is_file()

    quiet = compare_dir(dir_a, dir_b, ["-t", "0.08", "--metric", "yiq"])
    quiet_by_stem = {p["stem"]: p for p in quiet["pairs"]}
    assert quiet_by_stem["night"]["overThreshold"] == 1788


def test_server_context_manager() -> None:
    with OkdiffServer(["-t", "0.08"]) as srv:
        r1 = srv.compare({"base": str(D1_BASE), "comp": str(D1_COMP), "metric": "yiq"})
        r2 = srv.compare({
            "base": str(D2_BASE),
            "comp": str(D2_COMP),
            "metric": "oklab",
            "diffLines": True,
            "diffCols": True,
            "ignoreRegions": [{"x1": 0, "y1": 0, "x2": 10, "y2": 10}],
        })
        assert r1["overThreshold"] == 1788 and r2["overThreshold"] == 1790 and r2["ignored"] == 121
        assert r2["diffLines"] and r2["diffCols"]

        with pytest.raises(OkdiffError):
            srv.compare({"base": str(ROOT / "assets" / "missing.png"), "comp": str(D1_COMP)})
        with pytest.raises(OkdiffError, match="unknown metric"):
            srv.compare({"base": str(D1_BASE), "comp": str(D1_COMP), "metric": "invalid"})
        assert srv.compare({"base": str(D1_BASE), "comp": str(D1_COMP), "metric": "oklab"})["overThreshold"] == 0


def test_missing_file_raises_okdiff_error() -> None:
    with pytest.raises(OkdiffError) as exc_info:
        compare(ROOT / "assets" / "missing.png", D1_COMP)
    assert exc_info.value.exit_code == 2
