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
    "DeltaBin", "DiffReport", "Dimensions", "DirReport", "Metric",
    "OkdiffError", "OkdiffServer", "Region", "compare", "compare_dir",
    "read_delta_bin", "resolve_binary",
]

_EXE = "okdiff.exe" if sys.platform == "win32" else "okdiff"
_MODULE_DIR = Path(__file__).resolve().parent
_CLI_FLAGS = (
    ("threshold", "-t", "val"),
    ("metric", "--metric", "val"),
    ("aa", "--aa", "bool"),
    ("aa_color", "--aa-color", "val"),
    ("delta_map", "--delta-map", "eq"),
    ("diff_mask", "--diff-mask", "bool"),
    ("diff_overlay", "--diff-overlay", "bool_num"),
    ("diff_color", "--diff-color", "val"),
    ("output_diff_lines", "--output-diff-lines", "bool"),
    ("output_diff_cols", "--output-diff-cols", "bool"),
    ("delta_bin", "--delta-bin", "path"),
    ("threads", "-j", "val"),
    ("png_level", "--png-level", "val"),
)
_SERVER_WIRE = (
    ("threshold", "threshold"), ("metric", "metric"), ("antialiasing", "antialiasing"),
    ("diff_lines", "diffLines"), ("diff_cols", "diffCols"), ("diff_mask", "diffMask"),
    ("delta_map", "deltaMap"),
)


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

    @classmethod
    def from_wire(cls, raw: dict[str, Any]) -> DiffReport:
        b, c = raw.get("base") or {"w": 0, "h": 0}, raw.get("comp") or {"w": 0, "h": 0}
        return cls(
            stem=raw.get("stem"), request_id=raw.get("requestId"),
            base=Dimensions(int(b["w"]), int(b["h"])), comp=Dimensions(int(c["w"]), int(c["h"])),
            identical=int(raw.get("identical", 0)), nonidentical=int(raw.get("nonidentical", 0)),
            ignored=raw.get("ignored"), ignored_diff=raw.get("ignoredDiff"),
            threshold=raw.get("threshold"), over_threshold=raw.get("overThreshold"),
            aa_like=raw.get("aaLike"), overhang_base=raw.get("overhangBase"),
            overhang_base_opaque=raw.get("overhangBaseOpaque"),
            overhang_comp=raw.get("overhangComp"), overhang_comp_opaque=raw.get("overhangCompOpaque"),
            diff_lines=raw.get("diffLines"), diff_cols=raw.get("diffCols"), error=raw.get("error"),
        )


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


def _norm(p: PathLike) -> str:
    # Forward slashes avoid invalid backslash escapes when Zig prints raw `stem` JSON.
    return os.fspath(p).replace("\\", "/")


def resolve_binary(binary: PathLike | None = None) -> str:
    """Locate `okdiff` via explicit path, `OKDIFF_BIN`, repo `zig-out/bin`, or `PATH`."""
    if binary is not None:
        return os.fspath(binary)
    if env_bin := os.environ.get("OKDIFF_BIN"):
        return env_bin
    for cand in (_MODULE_DIR.parent / "zig-out" / "bin" / _EXE, Path.cwd() / "zig-out" / "bin" / _EXE):
        if cand.is_file():
            return str(cand)
    return _EXE


def _build_args(a: PathLike, b: PathLike, out: PathLike | None, is_dir: bool, opts: dict[str, Any]) -> list[str]:
    args = [_norm(a), _norm(b)]
    if out is not None:
        args.extend(["--diff-dir", _norm(out)] if is_dir else [_norm(out)])
    for key, flag, kind in _CLI_FLAGS:
        v = opts.get(key)
        if v is None or v is False:
            continue
        if kind == "bool":
            args.append(flag)
        elif kind == "val":
            args.extend([flag, str(v)])
        elif kind == "path":
            args.extend([flag, _norm(v)])
        elif kind == "eq":
            args.append(flag if v is True else f"{flag}={v}")
        elif kind == "bool_num":
            args.extend([flag] if v is True else [flag, str(v)])
    if ignore := opts.get("ignore"):
        args.extend(["-i", ",".join(r.to_cli() for r in ignore)])
    if out is None:
        args.append("--no-diff-image")
    args.append("--json")
    return args


def _run_json(bin_path: str, args: list[str]) -> dict[str, Any]:
    try:
        proc = subprocess.run([bin_path, *args], capture_output=True, text=True, encoding="utf-8", check=False)
    except OSError as exc:
        raise OkdiffError(f"failed to launch '{bin_path}': {exc}") from exc
    if proc.returncode != 0:
        raise OkdiffError(f"{bin_path}: {(proc.stderr or proc.stdout).strip() or f'exit {proc.returncode}'}", proc.returncode)
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise OkdiffError(f"failed to parse okdiff JSON: {exc}; raw={proc.stdout.strip()}", proc.returncode) from exc


def compare(base: PathLike, comp: PathLike, *, diff: PathLike | None = None, binary: PathLike | None = None, **opts: Any) -> DiffReport:
    """Compare two PNG files and return parsed pixel-measurement counts."""
    return DiffReport.from_wire(_run_json(resolve_binary(binary), _build_args(base, comp, diff, False, opts)))


def compare_dir(dir_a: PathLike, dir_b: PathLike, *, diff_dir: PathLike | None = None, binary: PathLike | None = None, **opts: Any) -> DirReport:
    """Compare matching `.png` stems across two directories."""
    raw = _run_json(resolve_binary(binary), _build_args(dir_a, dir_b, diff_dir, True, opts))
    return DirReport(
        pairs=[DiffReport.from_wire(p) for p in raw.get("pairs", [])],
        only_in_a=list(raw.get("onlyInA", [])),
        only_in_b=list(raw.get("onlyInB", [])),
    )


def read_delta_bin(path: PathLike) -> DeltaBin:
    """Decode a `--delta-bin` dump (`u32 w, h` little-endian + `w * h` `f32` values)."""
    raw = Path(path).read_bytes()
    if len(raw) < 8:
        raise OkdiffError(f"invalid delta binary: {len(raw)} bytes")
    w, h = struct.unpack_from("<II", raw, 0)
    expected = 8 + w * h * 4
    if len(raw) != expected:
        raise OkdiffError(f"expected {expected} bytes for {w}x{h}, got {len(raw)}")
    values = array("f")
    values.frombytes(raw[8:])
    if sys.byteorder != "little":
        values.byteswap()
    return DeltaBin(width=w, height=h, values=values)


class OkdiffServer:
    """Persistent `okdiff --server` stdio NDJSON client."""

    def __init__(self, *, binary: PathLike | None = None, **opts: Any) -> None:
        bin_path = resolve_binary(binary)
        args = ["--server"]
        for key, flag, kind in _CLI_FLAGS:
            v = opts.get(key)
            if v is None or v is False:
                continue
            if kind == "bool":
                args.append(flag)
            elif kind == "val":
                args.extend([flag, str(v)])
            elif kind == "bool_num":
                args.extend([flag] if v is True else [flag, str(v)])
        try:
            self._proc = subprocess.Popen(
                [bin_path, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, text=True, encoding="utf-8", bufsize=1,
            )
        except OSError as exc:
            raise OkdiffError(f"failed to launch '{bin_path}': {exc}") from exc
        self._next_id = 1
        self._closed = False

    def compare(self, base: PathLike, comp: PathLike, *, diff: PathLike | None = None, delta_bin: PathLike | None = None,
                ignore_regions: Sequence[Region] | None = None, **opts: Any) -> DiffReport:
        """Send one JSON request and return its parsed `DiffReport`."""
        if self._closed or self._proc.stdin is None or self._proc.stdout is None:
            raise OkdiffError("okdiff server is closed")
        req_id = self._next_id
        self._next_id += 1
        wire: dict[str, Any] = {"requestId": req_id, "base": _norm(base), "comp": _norm(comp)}
        if diff is not None:
            wire["diff"] = _norm(diff)
        if delta_bin is not None:
            wire["deltaBin"] = _norm(delta_bin)
        if ignore_regions is not None:
            wire["ignoreRegions"] = [r.to_wire() for r in ignore_regions]
        for py_key, wire_key in _SERVER_WIRE:
            if opts.get(py_key) is not None:
                wire[wire_key] = opts[py_key]

        self._proc.stdin.write(json.dumps(wire) + "\n")
        self._proc.stdin.flush()
        line = self._proc.stdout.readline()
        if not line:
            detail = self._proc.stderr.read().strip() if self._proc.stderr else ""
            code = self._proc.poll()
            raise OkdiffError(detail or f"okdiff server exited ({code})", code)
        payload = json.loads(line)
        if "error" in payload:
            raise OkdiffError(str(payload["error"]))
        return DiffReport.from_wire(payload)

    def close(self) -> None:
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
        for stream in (self._proc.stdout, self._proc.stderr):
            if stream is not None:
                stream.close()
        self._proc.wait(timeout=5)

    def __enter__(self) -> OkdiffServer:
        return self

    def __exit__(self, *_: object) -> None:
        self.close()
