from __future__ import annotations

from pathlib import Path
import shutil
import pytest

from okdiff import (
    OkdiffError,
    OkdiffServer,
    Region,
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


def test_compare_oklab_vs_yiq() -> None:
    ok1 = compare(D1_BASE, D1_COMP, threshold=0.08, metric="oklab")
    yq1 = compare(D1_BASE, D1_COMP, threshold=0.08, metric="yiq")
    assert ok1.identical == 151812
    assert ok1.nonidentical == 1788
    assert ok1.over_threshold == 0
    assert yq1.over_threshold == 1788
    assert ok1.changed is True

    ok2 = compare(D2_BASE, D2_COMP, threshold=0.08, metric="oklab")
    assert ok2.identical == 151810
    assert ok2.nonidentical == 1790
    assert ok2.over_threshold == 1790


def test_delta_bin_and_diff_image(tmp_path: Path) -> None:
    bin_path = tmp_path / "out.delta"
    out_png = tmp_path / "diff.png"
    rep = compare(D2_BASE, D2_COMP, diff=out_png, threshold=0.08, diff_overlay=0.5, output_diff_lines=True, delta_bin=bin_path)
    assert rep.over_threshold == 1790
    assert rep.diff_lines and len(rep.diff_lines) > 0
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
    shutil.copy2(D2_BASE, dir_b / "extra_b.png")

    report = compare_dir(dir_a, dir_b, diff_dir=out_dir, threshold=0.08, metric="oklab")
    assert len(report.pairs) == 1 and report.pairs[0].stem == "night"
    assert report.pairs[0].over_threshold == 0
    assert report.only_in_b == ["extra_b"]
    assert (out_dir / "night.png").is_file()

    quiet = compare_dir(dir_a, dir_b, threshold=0.08, metric="yiq")
    assert quiet.pairs[0].over_threshold == 1788


def test_server_context_manager() -> None:
    with OkdiffServer(threshold=0.08) as srv:
        r1 = srv.compare(D1_BASE, D1_COMP, metric="yiq")
        r2 = srv.compare(
            D2_BASE, D2_COMP, metric="oklab",
            diff_lines=True, diff_cols=True, ignore_regions=[Region(0, 0, 10, 10)],
        )
        assert r1.over_threshold == 1788 and r2.over_threshold == 1790 and r2.ignored == 121
        assert r2.diff_lines and r2.diff_cols

        with pytest.raises(OkdiffError):
            srv.compare(ROOT / "assets" / "missing.png", D1_COMP)
        assert srv.compare(D1_BASE, D1_COMP, metric="oklab").over_threshold == 0


def test_missing_file_raises_okdiff_error() -> None:
    with pytest.raises(OkdiffError) as exc_info:
        compare(ROOT / "assets" / "missing.png", D1_COMP)
    assert exc_info.value.exit_code == 2
