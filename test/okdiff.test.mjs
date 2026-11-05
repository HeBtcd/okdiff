import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { encodePng, decodePng } from "../png.mjs";
import { pixelToOklab, deltaE } from "../oklab.mjs";
import { compare } from "../compare.mjs";

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "okdiff-"));
const save = (name, img) => { const p = path.join(TMP, name); fs.writeFileSync(p, encodePng(img)); return p; };

const solid = (w, h, rgba) => {
  const data = Buffer.alloc(w * h * 4);
  for (let i = 0; i < w * h; i++) data.set(rgba, i * 4);
  return { width: w, height: h, data };
};

test("png codec round-trips RGBA", () => {
  const img = solid(8, 8, [10, 200, 30, 255]);
  img.data[4] = 99;
  const back = decodePng(encodePng(img));
  assert.equal(back.width, 8);
  assert.deepEqual(back.data, img.data);
});

test("oklab: black vs white deltaE = 1.0 in L", () => {
  const black = pixelToOklab(Buffer.from([0, 0, 0, 255]), 0);
  const white = pixelToOklab(Buffer.from([255, 255, 255, 255]), 0);
  assert.ok(Math.abs(black[0]) < 1e-6);
  assert.ok(Math.abs(white[0] - 1) < 1e-6);
  assert.ok(Math.abs(deltaE(black, white) - 1) < 1e-6);
});

test("identical images: match, zero diffs", () => {
  const a = save("a.png", solid(16, 16, [128, 64, 200, 255]));
  const b = save("b.png", solid(16, 16, [128, 64, 200, 255]));
  const r = compare(a, b);
  assert.equal(r.match, true);
  assert.equal(r.diffCount, 0);
});

test("one pixel different: counted, painted red in diff image", () => {
  const A = solid(16, 16, [255, 255, 255, 255]);
  const B = solid(16, 16, [255, 255, 255, 255]);
  B.data.set([0, 0, 0, 255], (3 * 16 + 5) * 4);
  const out = path.join(TMP, "diff.png");
  const r = compare(save("c.png", A), save("d.png", B), out);
  assert.equal(r.match, false);
  assert.equal(r.diffCount, 1);
  const img = decodePng(fs.readFileSync(out));
  const i = (3 * 16 + 5) * 4;
  assert.deepEqual([img.data[i], img.data[i + 1], img.data[i + 2]], [255, 0, 0]);
});

test("small perceptual delta within threshold: match", () => {
  // 3-step gray nudge — deltaE well below 0.1
  const a = save("e.png", solid(8, 8, [100, 100, 100, 255]));
  const b = save("f.png", solid(8, 8, [103, 103, 103, 255]));
  const r = compare(a, b, null, { threshold: 0.1 });
  assert.equal(r.match, true);
  assert.equal(r.diffCount, 0);
});

test("saturated hue shift of same lightness counts as diff (oklab sees chroma)", () => {
  const a = save("g.png", solid(8, 8, [255, 0, 0, 255]));
  const b = save("h.png", solid(8, 8, [0, 255, 0, 255]));
  const r = compare(a, b);
  assert.equal(r.diffCount, 64);
});

test("AA edge pixels: antialiasing:true excludes them (odiff semantics); default counts", () => {
  // A: hard edge black|white. B: same edge rendered half a pixel off — the
  // boundary column blends to mid-gray (the classic AA rasterization artifact).
  const mk = (softCol) => {
    const img = solid(9, 9, [0, 0, 0, 255]);
    for (let y = 0; y < 9; y++)
      for (let x = 5; x < 9; x++) img.data.set([255, 255, 255, 255], (y * 9 + x) * 4);
    if (softCol) for (let y = 0; y < 9; y++) img.data.set(softCol, (y * 9 + 4) * 4);
    return img;
  };
  const a = save("i.png", mk(null));                    // edge: col4 black
  const b = save("j.png", mk([128, 128, 128, 255]));    // edge: col4 gray blend
  const off = compare(a, b, null, { threshold: 0.1, antialiasing: true });
  const on = compare(a, b, null, { threshold: 0.1 });
  assert.equal(off.diffCount, 0, `AA col should be excluded, got ${JSON.stringify(off)}`);
  assert.equal(off.aaIgnored, 9);
  assert.equal(off.match, true);
  assert.equal(on.diffCount, 9);
  assert.equal(on.match, false);
});

test("dimension mismatch: honest report, exit-shaped reason", () => {
  const a = save("k.png", solid(8, 8, [0, 0, 0, 255]));
  const b = save("l.png", solid(16, 16, [0, 0, 0, 255]));
  const r = compare(a, b);
  assert.equal(r.match, false);
  assert.equal(r.reason, "dimensions differ");
});

test("unsupported PNG is a loud refusal, not a silent wrong answer", () => {
  const img = encodePng(solid(2, 2, [0, 0, 0, 255]));
  img[25] = 3; // color type 3 (palette) — unsupported
  assert.throws(() => decodePng(img), /color type/);
});
