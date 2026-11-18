import { spawn, spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

export type Metric = "oklab" | "yiq";
export interface Region { x1: number; y1: number; x2: number; y2: number; }
export interface Dimensions { w: number; h: number; }

export interface CompareOptions {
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

export interface DeltaBin { width: number; height: number; data: Float32Array; }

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
const EXE = process.platform === "win32" ? "okdiff.exe" : "okdiff";
// Zig emits raw path strings in JSON `stem`; forward slashes prevent invalid escapes on Windows.
const norm = (p: string): string => p.replace(/\\/g, "/");

const FLAG_SPECS: ReadonlyArray<readonly [keyof CompareOptions, string, "bool" | "val" | "eq" | "boolNum" | "path"]> = [
  ["threshold", "-t", "val"],
  ["metric", "--metric", "val"],
  ["aa", "--aa", "bool"],
  ["aaColor", "--aa-color", "val"],
  ["deltaMap", "--delta-map", "eq"],
  ["diffMask", "--diff-mask", "bool"],
  ["diffOverlay", "--diff-overlay", "boolNum"],
  ["diffColor", "--diff-color", "val"],
  ["outputDiffLines", "--output-diff-lines", "bool"],
  ["outputDiffCols", "--output-diff-cols", "bool"],
  ["deltaBin", "--delta-bin", "path"],
  ["threads", "-j", "val"],
  ["pngLevel", "--png-level", "val"],
];

/** Locate `okdiff` via explicit path, `OKDIFF_BIN`, repo `zig-out/bin`, or `PATH`. */
export function resolveBinary(binary?: string): string {
  if (binary) return binary;
  if (process.env.OKDIFF_BIN) return process.env.OKDIFF_BIN;
  for (const c of [path.resolve(MODULE_DIR, "../zig-out/bin", EXE), path.resolve(process.cwd(), "zig-out/bin", EXE)]) {
    if (existsSync(c)) return c;
  }
  return EXE;
}

function buildArgs(a: string, b: string, opts: CompareOptions & CompareDirOptions, isDir: boolean): string[] {
  const args = [norm(a), norm(b)];
  const out = isDir ? opts.diffDir : opts.diff;
  if (out) args.push(...(isDir ? ["--diff-dir", norm(out)] : [norm(out)]));
  for (const [key, flag, kind] of FLAG_SPECS) {
    const v = opts[key];
    if (v === undefined || v === false) continue;
    if (kind === "bool") args.push(flag);
    else if (kind === "val") args.push(flag, String(v));
    else if (kind === "path") args.push(flag, norm(String(v)));
    else if (kind === "eq") args.push(v === true ? flag : `${flag}=${v}`);
    else if (kind === "boolNum") args.push(...(v === true ? [flag] : [flag, String(v)]));
  }
  if (opts.ignore?.length) args.push("-i", opts.ignore.map((r) => `${r.x1}:${r.y1}-${r.x2}:${r.y2}`).join(","));
  if (!out) args.push("--no-diff-image");
  args.push("--json");
  return args;
}

function parseJson<T>(stdout: string, stderr: string, code: number | null, bin: string): T {
  if (code !== 0) throw new OkdiffError(`${bin}: ${(stderr || stdout).trim() || `exit code ${code}`}`, code);
  try {
    return JSON.parse(stdout) as T;
  } catch (e) {
    throw new OkdiffError(`failed to parse okdiff JSON: ${(e as Error).message}; raw=${stdout.trim()}`, code);
  }
}

function execAsync<T>(bin: string, args: string[]): Promise<T> {
  return new Promise((resolve, reject) => {
    const child = spawn(bin, args, { stdio: ["ignore", "pipe", "pipe"] });
    let out = "", err = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (d: string) => { out += d; });
    child.stderr.on("data", (d: string) => { err += d; });
    child.on("error", (e) => reject(new OkdiffError(`failed to launch '${bin}': ${e.message}`)));
    child.on("close", (code) => {
      try { resolve(parseJson<T>(out, err, code, bin)); } catch (e) { reject(e); }
    });
  });
}

/** Compare two PNG files asynchronously using the `okdiff` CLI. */
export const compare = (base: string, comp: string, opts: CompareOptions = {}): Promise<DiffReport> =>
  execAsync<DiffReport>(resolveBinary(opts.binary), buildArgs(base, comp, opts, false));

/** Compare two PNG files synchronously using the `okdiff` CLI. */
export function compareSync(base: string, comp: string, opts: CompareOptions = {}): DiffReport {
  const bin = resolveBinary(opts.binary);
  const res = spawnSync(bin, buildArgs(base, comp, opts, false), { encoding: "utf8" });
  if (res.error) throw new OkdiffError(`failed to launch '${bin}': ${res.error.message}`);
  return parseJson<DiffReport>(res.stdout ?? "", res.stderr ?? "", res.status, bin);
}

/** Compare matching `.png` stems across two directories asynchronously. */
export const compareDir = (dirA: string, dirB: string, opts: CompareDirOptions = {}): Promise<DirReport> =>
  execAsync<DirReport>(resolveBinary(opts.binary), buildArgs(dirA, dirB, opts, true));

function decodeDeltaBin(buf: Buffer): DeltaBin {
  if (buf.byteLength < 8) throw new OkdiffError(`invalid delta binary: ${buf.byteLength} bytes`);
  const width = buf.readUInt32LE(0), height = buf.readUInt32LE(4), expected = 8 + width * height * 4;
  if (buf.byteLength !== expected) throw new OkdiffError(`expected ${expected} bytes for ${width}x${height}, got ${buf.byteLength}`);
  const data = new Float32Array(width * height);
  for (let i = 0; i < data.length; i++) data[i] = buf.readFloatLE(8 + i * 4);
  return { width, height, data };
}

/** Decode a `--delta-bin` dump (`u32 w, h` little-endian + `f32` deltas). */
export const readDeltaBin = async (filePath: string): Promise<DeltaBin> => decodeDeltaBin(await readFile(filePath));
export const readDeltaBinSync = (filePath: string): DeltaBin => decodeDeltaBin(readFileSync(filePath));

/** Persistent `okdiff --server` stdio NDJSON client. */
export class OkdiffServer {
  readonly #child;
  readonly #pending = new Map<number, { resolve: (v: DiffReport) => void; reject: (e: Error) => void }>();
  #nextId = 1;
  #buf = "";
  #err = "";
  #closed = false;

  constructor(opts: ServerOptions = {}) {
    const bin = resolveBinary(opts.binary);
    const args = ["--server"];
    for (const [key, flag, kind] of FLAG_SPECS) {
      const v = (opts as CompareOptions)[key];
      if (v === undefined || v === false) continue;
      if (kind === "bool") args.push(flag);
      else if (kind === "val") args.push(flag, String(v));
      else if (kind === "boolNum") args.push(...(v === true ? [flag] : [flag, String(v)]));
    }
    this.#child = spawn(bin, args, { stdio: ["pipe", "pipe", "pipe"] });
    this.#child.stdout.setEncoding("utf8");
    this.#child.stderr.setEncoding("utf8");
    this.#child.stderr.on("data", (d: string) => { this.#err += d; });
    this.#child.stdout.on("data", (d: string) => {
      this.#buf += d;
      for (let nl = this.#buf.indexOf("\n"); nl !== -1; nl = this.#buf.indexOf("\n")) {
        const line = this.#buf.slice(0, nl).trim();
        this.#buf = this.#buf.slice(nl + 1);
        if (!line) continue;
        try {
          const msg = JSON.parse(line) as DiffReport;
          const entry = msg.requestId !== undefined ? this.#pending.get(msg.requestId) : undefined;
          if (!entry) continue;
          this.#pending.delete(msg.requestId!);
          if (msg.error) entry.reject(new OkdiffError(msg.error));
          else entry.resolve(msg);
        } catch { /* ignore non-JSON noise */ }
      }
    });
    const fail = (err: Error) => { this.#closed = true; this.#pending.forEach((p) => p.reject(err)); this.#pending.clear(); };
    this.#child.on("error", (e) => fail(new OkdiffError(`okdiff server failed: ${e.message}`)));
    this.#child.on("close", (code) => {
      if (this.#pending.size) fail(new OkdiffError(this.#err.trim() || `okdiff server exited (${code})`, code));
    });
  }

  /** Send one comparison request over stdio NDJSON. */
  compare(req: ServerRequest): Promise<DiffReport> {
    if (this.#closed) return Promise.reject(new OkdiffError("okdiff server is closed"));
    const requestId = this.#nextId++;
    const wire: Record<string, unknown> = { ...req, requestId, base: norm(req.base), comp: norm(req.comp) };
    if (req.diff !== undefined) wire.diff = norm(req.diff);
    if (req.deltaBin !== undefined) wire.deltaBin = norm(req.deltaBin);
    return new Promise((resolve, reject) => {
      this.#pending.set(requestId, { resolve, reject });
      this.#child.stdin.write(`${JSON.stringify(wire)}\n`);
    });
  }

  /** Gracefully shut down the `--server` process. */
  close(): Promise<void> {
    if (this.#closed) return Promise.resolve();
    this.#closed = true;
    return new Promise((resolve) => {
      if (this.#child.exitCode !== null) return resolve();
      this.#child.once("close", () => resolve());
      this.#child.stdin.write('{"command":"close"}\n');
      this.#child.stdin.end();
    });
  }

  [Symbol.asyncDispose](): Promise<void> { return this.close(); }
}
