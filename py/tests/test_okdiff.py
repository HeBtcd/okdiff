from __future__ import annotations

from pathlib import Path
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

ROOT = Path(__file__).resolve().parents[2]
DEMO1_BASE = ROOT / "assets" / "demo-1-base.png"
DEMO1_COMP = ROOT / "assets" / "demo-1-comp.png"
DEMO2_BASE = ROOT / "assets" / "demo-2-base.png"
DEMO2_COMP = ROOT / "assets" / "demo-2-comp.png"


def test_resolve_binary() -> None:
    assert resolve_binary().endswith(("okdiff", "okdiff.exe"))


def test_compare_oklab_vs_yiq() -> None:
    ok1 = compare(DEMO1_BASE, DEMO1_COMP, threshold=0.08, metric="oklab")
    yq1 = compare(DEMO1_BASE, DEMO1_COMP, threshold=0.08, metric="yiq")
    assert ok1.identical == 151812
    assert ok1.nonidentical == 1788
    assert ok1.over_threshold == 0
    assert yq1.over_threshold == 1788
    assert ok1.changed is True

    ok2 = compare(DEMO2_BASE, DEMO2_COMP, threshold=0.08, metric="oklab")
    assert ok2.identical == 151810
    assert ok2.nonidentical == 1790
    assert ok2.over_threshold == 1790


def test_delta_bin_roundtrip(tmp_path: Path) -> None:
    bin_path = tmp_path / "out.delta"
    rep = compare(DEMO2_BASE, DEMO2_COMP, threshold=0.08, delta_bin=bin_path)
    assert rep.over_threshold == 1790
    delta = read_delta_bin(bin_path)
    assert delta.width == 480
    assert delta.height == 320
    assert len(delta.values) == 480 * 320
    assert sum(1 for v in delta.values if v > 0.08) == 1790
    assert delta.at(0, 0) == 0.0


def test_compare_dir(tmp_path: Path) -> None:
    import shutil

    dir_a = tmp_path / "a"
    dir_b = tmp_path / "b"
    out_dir = tmp_path / "out"
    dir_a.mkdir()
    dir_b.mkdir()
    shutil.copy2(DEMO1_BASE, dir_a / "night.png")
    shutil.copy2(DEMO1_COMP, dir_b / "night.png")
    shutil.copy2(DEMO2_BASE, dir_b / "extra_b.png")

    report = compare_dir(dir_a, dir_b, diff_dir=out_dir, threshold=0.08, metric="oklab")
    assert len(report.pairs) == 1
    assert report.pairs[0].stem == "night"
    assert report.pairs[0].over_threshold == 0
    assert report.only_in_b == ["extra_b"]
    assert (out_dir / "night.png").is_file()


def test_server_context_manager() -> None:
    with OkdiffServer(threshold=0.08) as srv:
        r1 = srv.compare(DEMO1_BASE, DEMO1_COMP, metric="yiq")
        r2 = srv.compare(
            DEMO2_BASE,
            DEMO2_COMP,
            metric="oklab",
            diff_lines=True,
            diff_cols=True,
            ignore_regions=[Region(0, 0, 10, 10)],
        )
        assert r1.over_threshold == 1788
        assert r2.over_threshold == 1790
        assert r2.ignored == 121
        assert r2.diff_lines and len(r2.diff_lines) > 0
        assert r2.diff_cols and len(r2.diff_cols) > 0

        with pytest.raises(OkdiffError):
            srv.compare(ROOT / "assets" / "missing.png", DEMO1_COMP)
        r3 = srv.compare(DEMO1_BASE, DEMO1_COMP, metric="oklab")
        assert r3.over_threshold == 0


def test_compare_writes_diff_png_and_dir_without_diff_dir(tmp_path: Path) -> None:
    import shutil

    out_png = tmp_path / "diff.png"
    rep = compare(DEMO2_BASE, DEMO2_COMP, diff=out_png, threshold=0.08, diff_overlay=0.5)
    assert rep.over_threshold == 1790
    assert out_png.is_file()

    dir_a = tmp_path / "a"
    dir_b = tmp_path / "b"
    dir_a.mkdir()
    dir_b.mkdir()
    shutil.copy2(DEMO2_BASE, dir_a / "day.png")
    shutil.copy2(DEMO2_COMP, dir_b / "day.png")
    dir_rep = compare_dir(dir_a, dir_b, threshold=0.08)
    assert len(dir_rep.pairs) == 1
    assert dir_rep.pairs[0].over_threshold == 1790


def test_missing_file_raises_okdiff_error() -> None:
    with pytest.raises(OkdiffError) as exc_info:
        compare(ROOT / "assets" / "missing.png", DEMO1_COMP)
    assert exc_info.value.exit_code == 2
