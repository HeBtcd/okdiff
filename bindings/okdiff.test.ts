import assert from "node:assert/strict";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import {
  OkdiffError,
  OkdiffServer,
  compare,
  compareDir,
  compareSync,
  readDeltaBin,
  resolveBinary,
} from "./okdiff.ts";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const D1_BASE = path.join(ROOT, "assets/demo-1-base.png");
const D1_COMP = path.join(ROOT, "assets/demo-1-comp.png");
const D2_BASE = path.join(ROOT, "assets/demo-2-base.png");
const D2_COMP = path.join(ROOT, "assets/demo-2-comp.png");

test("resolveBinary finds local zig-out binary", () => {
  assert.match(resolveBinary(), /okdiff(\.exe)?$/);
});

test("compare and compareSync pass raw CLI flags and handle Windows paths", async () => {
  const oklab1 = await compare(D1_BASE, D1_COMP, ["-t", "0.08", "--metric", "oklab"]);
  const yiq1 = compareSync(D1_BASE, D1_COMP, ["-t", "0.08", "--metric", "yiq"]);
  assert.equal(oklab1.identical, 151812);
  assert.equal(oklab1.nonidentical, 1788);
  assert.equal(oklab1.overThreshold, 0);
  assert.equal(yiq1.overThreshold, 1788);

  const oklab2 = await compare(D2_BASE, D2_COMP, ["-t", "0.08", "--metric", "oklab"]);
  assert.equal(oklab2.identical, 151810);
  assert.equal(oklab2.nonidentical, 1790);
  assert.equal(oklab2.overThreshold, 1790);
});

test("compare writes --delta-bin and diff image", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "okdiff-ts-"));
  try {
    const binPath = path.join(tmp, "out.delta");
    const outPng = path.join(tmp, "diff.png");
    const rep = await compare(D2_BASE, D2_COMP, [
      outPng, "-t", "0.08", "--diff-overlay", "0.5", "--output-diff-lines", "--delta-bin", binPath,
    ]);
    assert.equal(rep.overThreshold, 1790);
    assert.ok((rep.diffLines?.length ?? 0) > 0);
    assert.equal(existsSync(outPng), true);

    const delta = await readDeltaBin(binPath);
    assert.equal(delta.width, 480);
    assert.equal(delta.height, 320);
    let above = 0;
    for (const v of delta.data) if (v > 0.08) above++;
    assert.equal(above, 1790);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("compareDir diffs matching stems and reports extras", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "okdiff-ts-dir-"));
  try {
    const dirA = path.join(tmp, "a"), dirB = path.join(tmp, "b"), diffDir = path.join(tmp, "out");
    mkdirSync(dirA);
    mkdirSync(dirB);
    copyFileSync(D1_BASE, path.join(dirA, "night.png"));
    copyFileSync(D1_COMP, path.join(dirB, "night.png"));
    copyFileSync(D2_BASE, path.join(dirA, "day.png"));
    copyFileSync(D2_COMP, path.join(dirB, "day.png"));
    copyFileSync(D2_BASE, path.join(dirA, "extra.png"));
    const report = await compareDir(dirA, dirB, [
      "--diff-dir", diffDir, "-t", "0.08", "--metric", "oklab", "--output-diff-lines", "--output-diff-cols", "-j", "1",
    ]);
    assert.equal(report.pairs.length, 2);
    const byStem = new Map(report.pairs.map((p) => [p.stem, p]));
    assert.equal(byStem.get("night")?.overThreshold, 0);
    assert.equal(byStem.get("day")?.overThreshold, 1790);
    assert.ok((byStem.get("day")?.diffLines?.length ?? 0) > 0);
    assert.ok((byStem.get("day")?.diffCols?.length ?? 0) > 0);
    assert.deepEqual(report.onlyInA, ["extra"]);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("OkdiffServer handles concurrent requests and error recovery", async () => {
  const server = new OkdiffServer(["-t", "0.08"]);
  try {
    const [r1, r2] = await Promise.all([
      server.compare({ base: D1_BASE, comp: D1_COMP, metric: "yiq" }),
      server.compare({
        base: D2_BASE,
        comp: D2_COMP,
        metric: "oklab",
        diffLines: true,
        diffCols: true,
        ignoreRegions: [{ x1: 0, y1: 0, x2: 10, y2: 10 }],
      }),
    ]);
    assert.equal(r1.overThreshold, 1788);
    assert.equal(r2.overThreshold, 1790);
    assert.equal(r2.ignored, 121);
    assert.ok((r2.diffLines?.length ?? 0) > 0);
    assert.ok((r2.diffCols?.length ?? 0) > 0);

    await assert.rejects(
      () => server.compare({ base: path.join(ROOT, "assets/missing.png"), comp: D1_COMP }),
      (err: unknown) => err instanceof OkdiffError,
    );
    await assert.rejects(
      () => server.compare({ base: D1_BASE, comp: D1_COMP, metric: "unknown" as "oklab" }),
      (err: unknown) => err instanceof OkdiffError && err.message.includes("unknown metric"),
    );
    const r3 = await server.compare({ base: D1_BASE, comp: D1_COMP, metric: "oklab" });
    assert.equal(r3.overThreshold, 0);
  } finally {
    await server.close();
  }
});

test("compare rejects missing files with OkdiffError", async () => {
  await assert.rejects(
    () => compare(path.join(ROOT, "assets/missing.png"), D1_COMP),
    (err: unknown) => err instanceof OkdiffError && err.exitCode === 2,
  );
});
