"""Zero-dependency Python interface to the `okdiff` SIMD PNG pixel-measurement CLI."""

from __future__ import annotations

from array import array
from dataclasses import dataclass
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
from typing import Any, Literal, Sequence

Metric = Literal["oklab", "yiq"]
PathLike = str | os.PathLike[str]

__all__ = [
    "DeltaBin",
    "DiffReport",
    "Dimensions",
    "DirReport",
    "Metric",
    "OkdiffError",
    "OkdiffServer",
    "Region",
    "compare",
    "compare_dir",
    "read_delta_bin",
    "resolve_binary",
]

_EXE_NAME = "okdiff.exe" if sys.platform == "win32" else "okdiff"
_MODULE_DIR = Path(__file__).resolve().parent


class OkdiffError(RuntimeError):
    """Raised when launching `okdiff`, decoding JSON, or validating inputs fails."""

    def __init__(self, message: str, exit_code: int | None = None) -> None:
        super().__init__(message)
        self.exit_code = exit_code


@dataclass(frozen=True, slots=True)
class Region:
    """Inclusive pixel rectangle (`x1:y1-x2:y2`) excluded from diff measurement."""

    x1: int
    y1: int
    x2: int
    y2: int

    def to_cli(self) -> str:
        return f"{self.x1}:{self.y1}-{self.x2}:{self.y2}"

    def to_wire(self) -> dict[str, int]:
        return {"x1": self.x1, "y1": self.y1, "x2": self.x2, "y2": self.y2}


@dataclass(frozen=True, slots=True)
class Dimensions:
    """Image pixel dimensions (`w` x `h`)."""

    w: int
    h: int


@dataclass(frozen=True, slots=True)
class DiffReport:
    """Structured measurement payload emitted by `--json` or `--server`."""

    base: Dimensions
    comp: Dimensions
    identical: int
    nonidentical: int
    stem: str | None = None
    request_id: int | None = None
    ignored: int | None = None
    ignored_diff: int | None = None
    threshold: float | None = None
    over_threshold: int | None = None
    aa_like: int | None = None
    overhang_base: int | None = None
    overhang_base_opaque: int | None = None
    overhang_comp: int | None = None
    overhang_comp_opaque: int | None = None
    diff_lines: list[int] | None = None
    diff_cols: list[int] | None = None
    error: str | None = None

    @property
    def changed(self) -> bool:
        return self.nonidentical > 0


@dataclass(frozen=True, slots=True)
class DirReport:
    """Batch directory comparison report (`pairs`, `only_in_a`, `only_in_b`)."""

    pairs: list[DiffReport]
    only_in_a: list[str]
    only_in_b: list[str]


@dataclass(frozen=True, slots=True)
class DeltaBin:
    """Decoded `--delta-bin` little-endian `f32` grid (`NaN` where unmeasured)."""

    width: int
    height: int
    values: array

    def at(self, x: int, y: int) -> float:
        if not (0 <= x < self.width and 0 <= y < self.height):
            raise IndexError(f"coordinate ({x}, {y}) outside {self.width}x{self.height}")
        return float(self.values[y * self.width + x])


def _norm_path(p: PathLike) -> str:
    # Normalize separators to `/` so `--json` `stem` output never embeds raw backslashes.
    return os.fspath(p).replace("\\", "/")


def resolve_binary(binary: PathLike | None = None) -> str:
    """Locate `okdiff` via explicit path, `OKDIFF_BIN`, repo `zig-out/bin`, or `PATH`."""
    if binary is not None:
        return os.fspath(binary)
    env_bin = os.environ.get("OKDIFF_BIN")
    if env_bin:
        return env_bin
    for candidate in (
        _MODULE_DIR.parent.parent / "zig-out" / "bin" / _EXE_NAME,
        Path.cwd() / "zig-out" / "bin" / _EXE_NAME,
    ):
        if candidate.is_file():
            return str(candidate)
    return _EXE_NAME


def _append_common_args(
    args: list[str],
    *,
    has_output: bool,
    threshold: float | None,
    metric: Metric | None,
    aa: bool,
    aa_color: str | None,
    delta_map: bool | float | None,
    diff_mask: bool,
    diff_overlay: bool | float | None,
    diff_color: str | None,
    output_diff_lines: bool,
    output_diff_cols: bool,
    ignore: Sequence[Region] | None,
    delta_bin: PathLike | None,
    threads: int | None,
    png_level: int | None,
) -> None:
    if threshold is not None:
        args.extend(["-t", str(threshold)])
    if metric is not None:
        args.extend(["--metric", metric])
    if aa:
        args.append("--aa")
    if aa_color is not None:
        args.extend(["--aa-color", aa_color])
    if delta_map is True:
        args.append("--delta-map")
    elif isinstance(delta_map, (int, float)):
        args.append(f"--delta-map={delta_map}")
    if diff_mask:
        args.append("--diff-mask")
    if diff_overlay is True:
        args.append("--diff-overlay")
    elif isinstance(diff_overlay, (int, float)):
        args.extend(["--diff-overlay", str(diff_overlay)])
    if diff_color is not None:
        args.extend(["--diff-color", diff_color])
    if output_diff_lines:
        args.append("--output-diff-lines")
    if output_diff_cols:
        args.append("--output-diff-cols")
    if ignore:
        args.extend(["-i", ",".join(r.to_cli() for r in ignore)])
    if delta_bin is not None:
        args.extend(["--delta-bin", _norm_path(delta_bin)])
    if not has_output:
        args.append("--no-diff-image")
    if threads is not None:
        args.extend(["-j", str(threads)])
    if png_level is not None:
        args.extend(["--png-level", str(png_level)])
    args.append("--json")


def _parse_report(raw: dict[str, Any]) -> DiffReport:
    base_d = raw.get("base") or {"w": 0, "h": 0}
    comp_d = raw.get("comp") or {"w": 0, "h": 0}
    return DiffReport(
        stem=raw.get("stem"),
        request_id=raw.get("requestId"),
        base=Dimensions(w=int(base_d["w"]), h=int(base_d["h"])),
        comp=Dimensions(w=int(comp_d["w"]), h=int(comp_d["h"])),
        identical=int(raw.get("identical", 0)),
        nonidentical=int(raw.get("nonidentical", 0)),
        ignored=raw.get("ignored"),
        ignored_diff=raw.get("ignoredDiff"),
        threshold=raw.get("threshold"),
        over_threshold=raw.get("overThreshold"),
        aa_like=raw.get("aaLike"),
        overhang_base=raw.get("overhangBase"),
        overhang_base_opaque=raw.get("overhangBaseOpaque"),
        overhang_comp=raw.get("overhangComp"),
        overhang_comp_opaque=raw.get("overhangCompOpaque"),
        diff_lines=raw.get("diffLines"),
        diff_cols=raw.get("diffCols"),
        error=raw.get("error"),
    )


def _run_json(bin_path: str, args: list[str]) -> dict[str, Any]:
    try:
        proc = subprocess.run(
            [bin_path, *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
    except OSError as exc:
        raise OkdiffError(f"failed to launch '{bin_path}': {exc}") from exc

    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip() or f"exit code {proc.returncode}"
        raise OkdiffError(f"{bin_path}: {detail}", exit_code=proc.returncode)

    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise OkdiffError(f"failed to parse okdiff JSON: {exc}; raw={proc.stdout.strip()}", proc.returncode) from exc


def compare(
    base: PathLike,
    comp: PathLike,
    *,
    diff: PathLike | None = None,
    threshold: float | None = None,
    metric: Metric | None = None,
    aa: bool = False,
    aa_color: str | None = None,
    delta_map: bool | float | None = None,
    diff_mask: bool = False,
    diff_overlay: bool | float | None = None,
    diff_color: str | None = None,
    output_diff_lines: bool = False,
    output_diff_cols: bool = False,
    ignore: Sequence[Region] | None = None,
    delta_bin: PathLike | None = None,
    threads: int | None = None,
    png_level: int | None = None,
    binary: PathLike | None = None,
) -> DiffReport:
    """Compare two PNG files and return parsed pixel-measurement counts."""
    args = [_norm_path(base), _norm_path(comp)]
    if diff is not None:
        args.append(_norm_path(diff))
    _append_common_args(
        args,
        has_output=diff is not None,
        threshold=threshold,
        metric=metric,
        aa=aa,
        aa_color=aa_color,
        delta_map=delta_map,
        diff_mask=diff_mask,
        diff_overlay=diff_overlay,
        diff_color=diff_color,
        output_diff_lines=output_diff_lines,
        output_diff_cols=output_diff_cols,
        ignore=ignore,
        delta_bin=delta_bin,
        threads=threads,
        png_level=png_level,
    )
    return _parse_report(_run_json(resolve_binary(binary), args))


def compare_dir(
    dir_a: PathLike,
    dir_b: PathLike,
    *,
    diff_dir: PathLike | None = None,
    threshold: float | None = None,
    metric: Metric | None = None,
    aa: bool = False,
    aa_color: str | None = None,
    delta_map: bool | float | None = None,
    diff_mask: bool = False,
    diff_overlay: bool | float | None = None,
    diff_color: str | None = None,
    output_diff_lines: bool = False,
    output_diff_cols: bool = False,
    ignore: Sequence[Region] | None = None,
    delta_bin: PathLike | None = None,
    threads: int | None = None,
    png_level: int | None = None,
    binary: PathLike | None = None,
) -> DirReport:
    """Compare matching `.png` file stems across two directories."""
    args = [_norm_path(dir_a), _norm_path(dir_b)]
    if diff_dir is not None:
        args.extend(["--diff-dir", _norm_path(diff_dir)])
    _append_common_args(
        args,
        has_output=diff_dir is not None,
        threshold=threshold,
        metric=metric,
        aa=aa,
        aa_color=aa_color,
        delta_map=delta_map,
        diff_mask=diff_mask,
        diff_overlay=diff_overlay,
        diff_color=diff_color,
        output_diff_lines=output_diff_lines,
        output_diff_cols=output_diff_cols,
        ignore=ignore,
        delta_bin=delta_bin,
        threads=threads,
        png_level=png_level,
    )
    raw = _run_json(resolve_binary(binary), args)
    return DirReport(
        pairs=[_parse_report(p) for p in raw.get("pairs", [])],
        only_in_a=list(raw.get("onlyInA", [])),
        only_in_b=list(raw.get("onlyInB", [])),
    )


def read_delta_bin(path: PathLike) -> DeltaBin:
    """Decode a `--delta-bin` dump (`u32 w, h` little-endian + `w * h` `f32` values)."""
    raw = Path(path).read_bytes()
    if len(raw) < 8:
        raise OkdiffError(f"invalid delta binary: expected >= 8 bytes, got {len(raw)}")
    w, h = struct.unpack_from("<II", raw, 0)
    expected = 8 + w * h * 4
    if len(raw) != expected:
        raise OkdiffError(f"invalid delta binary: expected {expected} bytes for {w}x{h}, got {len(raw)}")
    values = array("f")
    values.frombytes(raw[8:])
    if sys.byteorder != "little":
        values.byteswap()
    return DeltaBin(width=w, height=h, values=values)


class OkdiffServer:
    """Persistent `okdiff --server` stdio NDJSON client."""

    def __init__(
        self,
        *,
        metric: Metric | None = None,
        threshold: float | None = None,
        aa: bool = False,
        aa_color: str | None = None,
        diff_color: str | None = None,
        diff_overlay: bool | float | None = None,
        threads: int | None = None,
        png_level: int | None = None,
        binary: PathLike | None = None,
    ) -> None:
        bin_path = resolve_binary(binary)
        args = ["--server"]
        if metric is not None:
            args.extend(["--metric", metric])
        if threshold is not None:
            args.extend(["-t", str(threshold)])
        if aa:
            args.append("--aa")
        if aa_color is not None:
            args.extend(["--aa-color", aa_color])
        if diff_color is not None:
            args.extend(["--diff-color", diff_color])
        if diff_overlay is True:
            args.append("--diff-overlay")
        elif isinstance(diff_overlay, (int, float)):
            args.extend(["--diff-overlay", str(diff_overlay)])
        if threads is not None:
            args.extend(["-j", str(threads)])
        if png_level is not None:
            args.extend(["--png-level", str(png_level)])

        try:
            self._proc = subprocess.Popen(
                [bin_path, *args],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                bufsize=1,
            )
        except OSError as exc:
            raise OkdiffError(f"failed to launch '{bin_path}': {exc}") from exc
        self._next_id = 1
        self._closed = False

    def compare(
        self,
        base: PathLike,
        comp: PathLike,
        *,
        diff: PathLike | None = None,
        threshold: float | None = None,
        metric: Metric | None = None,
        antialiasing: bool | None = None,
        diff_lines: bool | None = None,
        diff_cols: bool | None = None,
        diff_mask: bool | None = None,
        delta_map: float | None = None,
        delta_bin: PathLike | None = None,
        ignore_regions: Sequence[Region] | None = None,
    ) -> DiffReport:
        """Send one JSON request and return its parsed `DiffReport`."""
        if self._closed or self._proc.stdin is None or self._proc.stdout is None:
            raise OkdiffError("okdiff server is closed")
        req_id = self._next_id
        self._next_id += 1
        wire: dict[str, Any] = {
            "requestId": req_id,
            "base": _norm_path(base),
            "comp": _norm_path(comp),
        }
        if diff is not None:
            wire["diff"] = _norm_path(diff)
        if threshold is not None:
            wire["threshold"] = threshold
        if metric is not None:
            wire["metric"] = metric
        if antialiasing is not None:
            wire["antialiasing"] = antialiasing
        if diff_lines is not None:
            wire["diffLines"] = diff_lines
        if diff_cols is not None:
            wire["diffCols"] = diff_cols
        if diff_mask is not None:
            wire["diffMask"] = diff_mask
        if delta_map is not None:
            wire["deltaMap"] = delta_map
        if delta_bin is not None:
            wire["deltaBin"] = _norm_path(delta_bin)
        if ignore_regions is not None:
            wire["ignoreRegions"] = [r.to_wire() for r in ignore_regions]

        self._proc.stdin.write(json.dumps(wire) + "\n")
        self._proc.stdin.flush()

        line = self._proc.stdout.readline()
        if not line:
            err_detail = self._proc.stderr.read().strip() if self._proc.stderr else ""
            code = self._proc.poll()
            raise OkdiffError(err_detail or f"okdiff server exited unexpectedly ({code})", code)

        payload = json.loads(line)
        if "error" in payload:
            raise OkdiffError(str(payload["error"]))
        return _parse_report(payload)

    def close(self) -> None:
        """Close stdin gracefully and wait for the server process."""
        if self._closed:
            return
        self._closed = True
        if self._proc.stdin is not None and not self._proc.stdin.closed:
            try:
                self._proc.stdin.write('{"command":"close"}\n')
                self._proc.stdin.flush()
                self._proc.stdin.close()
            except OSError:
                pass
        if self._proc.stdout is not None:
            self._proc.stdout.close()
        if self._proc.stderr is not None:
            self._proc.stderr.close()
        self._proc.wait(timeout=5)

    def __enter__(self) -> OkdiffServer:
        return self

    def __exit__(self, *_: object) -> None:
        self.close()
