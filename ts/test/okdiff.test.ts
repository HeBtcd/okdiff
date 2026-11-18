import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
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
} from "../src/index.ts";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const DEMO1_BASE = path.join(ROOT, "assets/demo-1-base.png");
const DEMO1_COMP = path.join(ROOT, "assets/demo-1-comp.png");
const DEMO2_BASE = path.join(ROOT, "assets/demo-2-base.png");
const DEMO2_COMP = path.join(ROOT, "assets/demo-2-comp.png");

test("resolveBinary finds local zig-out binary", () => {
  const bin = resolveBinary();
  assert.match(bin, /okdiff(\.exe)?$/);
});

test("compare and compareSync match oklab vs yiq counts on demo assets", async () => {
  const oklab1 = await compare(DEMO1_BASE, DEMO1_COMP, { threshold: 0.08, metric: "oklab" });
  const yiq1 = compareSync(DEMO1_BASE, DEMO1_COMP, { threshold: 0.08, metric: "yiq" });
  assert.equal(oklab1.identical, 151812);
  assert.equal(oklab1.nonidentical, 1788);
  assert.equal(oklab1.overThreshold, 0);
  assert.equal(yiq1.overThreshold, 1788);

  const oklab2 = await compare(DEMO2_BASE, DEMO2_COMP, { threshold: 0.08, metric: "oklab" });
  assert.equal(oklab2.identical, 151810);
  assert.equal(oklab2.nonidentical, 1790);
  assert.equal(oklab2.overThreshold, 1790);
});

test("compare writes --delta-bin and readDeltaBin decodes float32 grid", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "okdiff-ts-"));
  try {
    const binPath = path.join(tmp, "out.delta");
    const rep = await compare(DEMO2_BASE, DEMO2_COMP, { threshold: 0.08, deltaBin: binPath });
    assert.equal(rep.overThreshold, 1790);
    const delta = await readDeltaBin(binPath);
    assert.equal(delta.width, 480);
    assert.equal(delta.height, 320);
    assert.equal(delta.data.length, 480 * 320);
    let above = 0;
    for (const v of delta.data) {
      if (v > 0.08) above++;
    }
    assert.equal(above, 1790);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("compareDir diffs matching stems and reports extras", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "okdiff-ts-dir-"));
  const { copyFileSync, mkdirSync } = await import("node:fs");
  try {
    const dirA = path.join(tmp, "a");
    const dirB = path.join(tmp, "b");
    const diffDir = path.join(tmp, "out");
    mkdirSync(dirA);
    mkdirSync(dirB);
    copyFileSync(DEMO1_BASE, path.join(dirA, "night.png"));
    copyFileSync(DEMO1_COMP, path.join(dirB, "night.png"));
    copyFileSync(DEMO2_BASE, path.join(dirA, "extra.png"));
    const report = await compareDir(dirA, dirB, { diffDir, threshold: 0.08, metric: "oklab" });
    assert.equal(report.pairs.length, 1);
    assert.equal(report.pairs[0].stem, "night");
    assert.equal(report.pairs[0].overThreshold, 0);
    assert.deepEqual(report.onlyInA, ["extra"]);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("OkdiffServer processes sequential requests and recovers from errors", async () => {
  const server = new OkdiffServer({ threshold: 0.08 });
  try {
    const [r1, r2] = await Promise.all([
      server.compare({ base: DEMO1_BASE, comp: DEMO1_COMP, metric: "yiq" }),
      server.compare({
        base: DEMO2_BASE,
        comp: DEMO2_COMP,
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
      () => server.compare({ base: path.join(ROOT, "assets/missing.png"), comp: DEMO1_COMP }),
      (err: unknown) => err instanceof OkdiffError,
    );
    const r3 = await server.compare({ base: DEMO1_BASE, comp: DEMO1_COMP, metric: "oklab" });
    assert.equal(r3.overThreshold, 0);
  } finally {
    await server.close();
  }
});

test("compare writes diff image when diff path is given", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "okdiff-ts-img-"));
  const { existsSync } = await import("node:fs");
  try {
    const outPng = path.join(tmp, "diff.png");
    const rep = await compare(DEMO2_BASE, DEMO2_COMP, {
      diff: outPng,
      threshold: 0.08,
      diffOverlay: 0.5,
      outputDiffLines: true,
    });
    assert.equal(rep.overThreshold, 1790);
    assert.ok((rep.diffLines?.length ?? 0) > 0);
    assert.equal(existsSync(outPng), true);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("compare rejects missing files with OkdiffError", async () => {
  await assert.rejects(
    () => compare(path.join(ROOT, "assets/does-not-exist.png"), DEMO1_COMP),
    (err: unknown) => err instanceof OkdiffError && err.exitCode === 2,
  );
});
