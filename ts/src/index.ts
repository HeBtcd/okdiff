import { spawn, spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export type Metric = "oklab" | "yiq";

export interface Region {
  x1: number;
  y1: number;
  x2: number;
  y2: number;
}

export interface Dimensions {
  w: number;
  h: number;
}

export interface CompareOptions {
  /** Output diff PNG path; omit to pass `--no-diff-image`. */
  diff?: string;
  threshold?: number;
  metric?: Metric;
  aa?: boolean;
  aaColor?: string;
  deltaMap?: boolean | number;
  diffMask?: boolean;
  diffOverlay?: boolean | number;
  diffColor?: string;
  outputDiffLines?: boolean;
  outputDiffCols?: boolean;
  ignore?: Region[];
  deltaBin?: string;
  threads?: number;
  pngLevel?: number;
  binary?: string;
}

export interface CompareDirOptions extends Omit<CompareOptions, "diff"> {
  diffDir?: string;
}

export interface DiffReport {
  stem?: string;
  requestId?: number;
  base: Dimensions;
  comp: Dimensions;
  identical: number;
  nonidentical: number;
  ignored?: number;
  ignoredDiff?: number;
  threshold?: number;
  overThreshold?: number;
  aaLike?: number;
  overhangBase?: number;
  overhangBaseOpaque?: number;
  overhangComp?: number;
  overhangCompOpaque?: number;
  diffLines?: number[];
  diffCols?: number[];
  error?: string;
}

export interface DirReport {
  pairs: DiffReport[];
  onlyInA?: string[];
  onlyInB?: string[];
}

export interface DeltaBin {
  width: number;
  height: number;
  data: Float32Array;
}

export interface ServerOptions {
  metric?: Metric;
  threshold?: number;
  aa?: boolean;
  aaColor?: string;
  diffColor?: string;
  diffOverlay?: boolean | number;
  threads?: number;
  pngLevel?: number;
  binary?: string;
}

export interface ServerRequest {
  base: string;
  comp: string;
  diff?: string;
  threshold?: number;
  metric?: Metric;
  antialiasing?: boolean;
  diffLines?: boolean;
  diffCols?: boolean;
  diffMask?: boolean;
  deltaMap?: number;
  deltaBin?: string;
  ignoreRegions?: Region[];
}

export class OkdiffError extends Error {
  readonly exitCode: number | null;
  constructor(message: string, exitCode: number | null = null) {
    super(message);
    this.name = "OkdiffError";
    this.exitCode = exitCode;
  }
}

const MODULE_DIR = path.dirname(fileURLToPath(import.meta.url));
const EXE_NAME = process.platform === "win32" ? "okdiff.exe" : "okdiff";

function normalizePath(p: string): string {
  // Zig's JSON emitter writes paths verbatim, so forward slashes avoid invalid backslash escapes on Windows.
  return p.replace(/\\/g, "/");
}

/** Locate the `okdiff` binary via explicit arg, `OKDIFF_BIN`, repo `zig-out/bin`, or `PATH`. */
export function resolveBinary(binary?: string): string {
  if (binary) return binary;
  if (process.env.OKDIFF_BIN) return process.env.OKDIFF_BIN;
  const candidates = [
    path.resolve(MODULE_DIR, "../../zig-out/bin", EXE_NAME),
    path.resolve(process.cwd(), "zig-out/bin", EXE_NAME),
  ];
  for (const c of candidates) {
    if (existsSync(c)) return c;
  }
  return EXE_NAME;
}

function appendCommonArgs(args: string[], opts: Omit<CompareOptions, "diff" | "binary">, hasOutput: boolean): void {
  if (opts.threshold !== undefined) args.push("-t", String(opts.threshold));
  if (opts.metric) args.push("--metric", opts.metric);
  if (opts.aa) args.push("--aa");
  if (opts.aaColor) args.push("--aa-color", opts.aaColor);
  if (opts.deltaMap === true) args.push("--delta-map");
  else if (typeof opts.deltaMap === "number") args.push(`--delta-map=${opts.deltaMap}`);
  if (opts.diffMask) args.push("--diff-mask");
  if (opts.diffOverlay === true) args.push("--diff-overlay");
  else if (typeof opts.diffOverlay === "number") args.push("--diff-overlay", String(opts.diffOverlay));
  if (opts.diffColor) args.push("--diff-color", opts.diffColor);
  if (opts.outputDiffLines) args.push("--output-diff-lines");
  if (opts.outputDiffCols) args.push("--output-diff-cols");
  if (opts.ignore?.length) {
    args.push("-i", opts.ignore.map((r) => `${r.x1}:${r.y1}-${r.x2}:${r.y2}`).join(","));
  }
  if (opts.deltaBin) args.push("--delta-bin", normalizePath(opts.deltaBin));
  if (!hasOutput) args.push("--no-diff-image");
  if (opts.threads !== undefined) args.push("-j", String(opts.threads));
  if (opts.pngLevel !== undefined) args.push("--png-level", String(opts.pngLevel));
  args.push("--json");
}

function buildCompareArgs(base: string, comp: string, opts: CompareOptions = {}): string[] {
  const args = [normalizePath(base), normalizePath(comp)];
  if (opts.diff) args.push(normalizePath(opts.diff));
  appendCommonArgs(args, opts, Boolean(opts.diff));
  return args;
}

function buildDirArgs(dirA: string, dirB: string, opts: CompareDirOptions = {}): string[] {
  const args = [normalizePath(dirA), normalizePath(dirB)];
  if (opts.diffDir) args.push("--diff-dir", normalizePath(opts.diffDir));
  appendCommonArgs(args, opts, Boolean(opts.diffDir));
  return args;
}

function parseJsonOutput<T>(stdout: string, stderr: string, exitCode: number | null, bin: string): T {
  if (exitCode !== 0) {
    const detail = (stderr || stdout).trim() || `exit code ${exitCode}`;
    throw new OkdiffError(`${bin}: ${detail}`, exitCode);
  }
  try {
    return JSON.parse(stdout) as T;
  } catch (err) {
    throw new OkdiffError(`failed to parse okdiff JSON: ${(err as Error).message}; raw=${stdout.trim()}`, exitCode);
  }
}

function runCliAsync<T>(bin: string, args: string[]): Promise<T> {
  return new Promise((resolve, reject) => {
    const child = spawn(bin, args, { stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      stdout += chunk;
    });
    child.stderr.on("data", (chunk: string) => {
      stderr += chunk;
    });
    child.on("error", (err) => {
      reject(new OkdiffError(`failed to launch '${bin}': ${err.message}`, null));
    });
    child.on("close", (code) => {
      try {
        resolve(parseJsonOutput<T>(stdout, stderr, code, bin));
      } catch (e) {
        reject(e);
      }
    });
  });
}

/** Compare two PNG files asynchronously using the `okdiff` CLI. */
export function compare(base: string, comp: string, options: CompareOptions = {}): Promise<DiffReport> {
  const bin = resolveBinary(options.binary);
  return runCliAsync<DiffReport>(bin, buildCompareArgs(base, comp, options));
}

/** Compare two PNG files synchronously using the `okdiff` CLI. */
export function compareSync(base: string, comp: string, options: CompareOptions = {}): DiffReport {
  const bin = resolveBinary(options.binary);
  const res = spawnSync(bin, buildCompareArgs(base, comp, options), { encoding: "utf8" });
  if (res.error) throw new OkdiffError(`failed to launch '${bin}': ${res.error.message}`, null);
  return parseJsonOutput<DiffReport>(res.stdout ?? "", res.stderr ?? "", res.status, bin);
}

/** Compare matching `.png` stems across two directories asynchronously. */
export function compareDir(dirA: string, dirB: string, options: CompareDirOptions = {}): Promise<DirReport> {
  const bin = resolveBinary(options.binary);
  return runCliAsync<DirReport>(bin, buildDirArgs(dirA, dirB, options));
}

function decodeDeltaBin(buf: Buffer): DeltaBin {
  if (buf.byteLength < 8) {
    throw new OkdiffError(`invalid delta binary: expected >= 8 bytes, got ${buf.byteLength}`);
  }
  const width = buf.readUInt32LE(0);
  const height = buf.readUInt32LE(4);
  const expected = 8 + width * height * 4;
  if (buf.byteLength !== expected) {
    throw new OkdiffError(`invalid delta binary: expected ${expected} bytes for ${width}x${height}, got ${buf.byteLength}`);
  }
  const data = new Float32Array(width * height);
  for (let i = 0; i < data.length; i++) {
    data[i] = buf.readFloatLE(8 + i * 4);
  }
  return { width, height, data };
}

/** Read a `--delta-bin` binary dump (`u32 w, h` little-endian + `f32` deltas). */
export async function readDeltaBin(filePath: string): Promise<DeltaBin> {
  return decodeDeltaBin(await readFile(filePath));
}

/** Synchronously read a `--delta-bin` binary dump. */
export function readDeltaBinSync(filePath: string): DeltaBin {
  return decodeDeltaBin(readFileSync(filePath));
}

interface PendingRequest {
  resolve: (value: DiffReport) => void;
  reject: (err: Error) => void;
}

/** Persistent `okdiff --server` stdio NDJSON worker for low-latency batch measurements. */
export class OkdiffServer {
  readonly #child;
  readonly #pending = new Map<number, PendingRequest>();
  #nextId = 1;
  #buf = "";
  #stderr = "";
  #closed = false;

  constructor(options: ServerOptions = {}) {
    const bin = resolveBinary(options.binary);
    const args = ["--server"];
    if (options.metric) args.push("--metric", options.metric);
    if (options.threshold !== undefined) args.push("-t", String(options.threshold));
    if (options.aa) args.push("--aa");
    if (options.aaColor) args.push("--aa-color", options.aaColor);
    if (options.diffColor) args.push("--diff-color", options.diffColor);
    if (options.diffOverlay === true) args.push("--diff-overlay");
    else if (typeof options.diffOverlay === "number") args.push("--diff-overlay", String(options.diffOverlay));
    if (options.threads !== undefined) args.push("-j", String(options.threads));
    if (options.pngLevel !== undefined) args.push("--png-level", String(options.pngLevel));

    this.#child = spawn(bin, args, { stdio: ["pipe", "pipe", "pipe"] });
    this.#child.stdout.setEncoding("utf8");
    this.#child.stderr.setEncoding("utf8");
    this.#child.stderr.on("data", (chunk: string) => {
      this.#stderr += chunk;
    });
    this.#child.stdout.on("data", (chunk: string) => {
      this.#buf += chunk;
      let nl = this.#buf.indexOf("\n");
      while (nl !== -1) {
        const line = this.#buf.slice(0, nl).trim();
        this.#buf = this.#buf.slice(nl + 1);
        if (line) this.#handleLine(line);
        nl = this.#buf.indexOf("\n");
      }
    });
    this.#child.on("error", (err) => {
      this.#failAll(new OkdiffError(`okdiff server failed: ${err.message}`, null));
    });
    this.#child.on("close", (code) => {
      if (this.#pending.size > 0) {
        const msg = this.#stderr.trim() || `okdiff server exited unexpectedly (${code})`;
        this.#failAll(new OkdiffError(msg, code));
      }
    });
  }

  #handleLine(line: string): void {
    let payload: DiffReport;
    try {
      payload = JSON.parse(line) as DiffReport;
    } catch {
      return;
    }
    const id = payload.requestId;
    if (id === undefined) return;
    const entry = this.#pending.get(id);
    if (!entry) return;
    this.#pending.delete(id);
    if (payload.error) {
      entry.reject(new OkdiffError(payload.error));
    } else {
      entry.resolve(payload);
    }
  }

  #failAll(err: Error): void {
    this.#closed = true;
    for (const entry of this.#pending.values()) entry.reject(err);
    this.#pending.clear();
  }

  /** Send one comparison request over the open `--server` stdio stream. */
  compare(req: ServerRequest): Promise<DiffReport> {
    if (this.#closed) return Promise.reject(new OkdiffError("okdiff server is closed"));
    const requestId = this.#nextId++;
    const wire: Record<string, unknown> = {
      requestId,
      base: normalizePath(req.base),
      comp: normalizePath(req.comp),
    };
    if (req.diff !== undefined) wire.diff = normalizePath(req.diff);
    if (req.threshold !== undefined) wire.threshold = req.threshold;
    if (req.metric !== undefined) wire.metric = req.metric;
    if (req.antialiasing !== undefined) wire.antialiasing = req.antialiasing;
    if (req.diffLines !== undefined) wire.diffLines = req.diffLines;
    if (req.diffCols !== undefined) wire.diffCols = req.diffCols;
    if (req.diffMask !== undefined) wire.diffMask = req.diffMask;
    if (req.deltaMap !== undefined) wire.deltaMap = req.deltaMap;
    if (req.deltaBin !== undefined) wire.deltaBin = normalizePath(req.deltaBin);
    if (req.ignoreRegions !== undefined) wire.ignoreRegions = req.ignoreRegions;

    return new Promise((resolve, reject) => {
      this.#pending.set(requestId, { resolve, reject });
      this.#child.stdin.write(`${JSON.stringify(wire)}\n`);
    });
  }

  /** Gracefully shut down the `--server` worker process. */
  close(): Promise<void> {
    if (this.#closed) return Promise.resolve();
    this.#closed = true;
    return new Promise((resolve) => {
      if (this.#child.exitCode !== null) {
        resolve();
        return;
      }
      this.#child.once("close", () => resolve());
      this.#child.stdin.write('{"command":"close"}\n');
      this.#child.stdin.end();
    });
  }

  [Symbol.asyncDispose](): Promise<void> {
    return this.close();
  }
}
