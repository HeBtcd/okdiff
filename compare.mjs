// okdiff comparator — odiff-compatible result shape, Oklab deltaE distance,
// antialiasing exclusion ported from pixelmatch (evaluated on Oklab L).
import fs from "node:fs";
import { decodePng, encodePng } from "./png.mjs";
import { pixelToOklab } from "./oklab.mjs";

const load = (src) => (Buffer.isBuffer(src) ? decodePng(src) : decodePng(fs.readFileSync(src)));

const sameColor = (data, a, b) =>
  data[a] === data[b] && data[a + 1] === data[b + 1] &&
  data[a + 2] === data[b + 2] && data[a + 3] === data[b + 3];

// >2 identical-colour neighbours (pixelmatch hasManySiblings)
const hasManySiblings = (img, x1, y1) => {
  const x0 = Math.max(x1 - 1, 0), y0 = Math.max(y1 - 1, 0);
  const x2 = Math.min(x1 + 1, img.width - 1), y2 = Math.min(y1 + 1, img.height - 1);
  const pos = (y1 * img.width + x1) * 4;
  let s = 0;
  for (let y = y0; y <= y2; y++) for (let x = x0; x <= x2; x++) {
    if (x === x1 && y === y1) continue;
    if (sameColor(img.data, (y * img.width + x) * 4, pos) && ++s > 2) return true;
  }
  return false;
};

// pixelmatch's AA test, luminance read as Oklab L: the pixel is AA when its L
// is an extremum of the neighbourhood and that extremum pixel is a flat-area
// sibling cluster in BOTH images.
const antialiased = (img, x1, y1, img2) => {
  const x0 = Math.max(x1 - 1, 0), y0 = Math.max(y1 - 1, 0);
  const x2 = Math.min(x1 + 1, img.width - 1), y2 = Math.min(y1 + 1, img.height - 1);
  const pos = y1 * img.width + x1;
  let zeroes = x1 === x0 || x1 === x2 || y1 === y0 || y1 === y2 ? 1 : 0;
  let min = 0, max = 0, minX = 0, minY = 0, maxX = 0, maxY = 0;
  for (let y = y0; y <= y2; y++) for (let x = x0; x <= x2; x++) {
    if (x === x1 && y === y1) continue;
    const d = img.labs[(y * img.width + x) * 3] - img.labs[pos * 3];
    if (d === 0) { if (++zeroes > 2) return false; continue; }
    if (d < min) { min = d; minX = x; minY = y; }
    if (d > max) { max = d; maxX = x; maxY = y; }
  }
  if (min === 0 || max === 0) return false;
  return (hasManySiblings(img, minX, minY) && hasManySiblings(img2, minX, minY)) ||
         (hasManySiblings(img, maxX, maxY) && hasManySiblings(img2, maxX, maxY));
};

const toLabs = (img) => {
  const labs = new Float64Array(img.width * img.height * 3);
  for (let i = 0; i < img.width * img.height; i++) {
    const p = pixelToOklab(img.data, i * 4);
    labs[i * 3] = p[0]; labs[i * 3 + 1] = p[1]; labs[i * 3 + 2] = p[2];
  }
  return labs;
};

// odiff-compatible surface: compare(a, b, diffPath, { antialiasing, threshold }).
// antialiasing: true → detect and exclude AA residue (odiff semantics; default off).
export function compare(srcA, srcB, diffPath, { threshold = 0.1, antialiasing = false } = {}) {
  const A = load(srcA), B = load(srcB);
  const w = Math.max(A.width, B.width), h = Math.max(A.height, B.height);
  const sameSize = A.width === B.width && A.height === B.height;

  const labsA = toLabs(A), labsB = toLabs(B);
  const imgA = { ...A, labs: labsA }, imgB = { ...B, labs: labsB };
  const THRESH_SQ = threshold * threshold;

  const diff = Buffer.alloc(w * h * 4);
  let diffCount = 0, aaCount = 0;

  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x, gi = i * 4;
      const inside = sameSize && x < A.width && y < A.height;
      const p = i * 3;
      const d = inside
        ? Math.sqrt((labsA[p] - labsB[p]) ** 2 + (labsA[p + 1] - labsB[p + 1]) ** 2 + (labsA[p + 2] - labsB[p + 2]) ** 2)
        : 1;

      const isAa = antialiasing && inside && d > threshold && d < 1 &&
        (antialiased(imgA, x, y, imgB) || antialiased(imgB, x, y, imgA));

      if (inside && d <= threshold) {
        const v = Math.round(255 * (labsA[p] * 0.3 + labsB[p] * 0.7));
        diff[gi] = diff[gi + 1] = diff[gi + 2] = Math.min(255, v + 32);
        diff[gi + 3] = 255;
      } else if (isAa) {
        aaCount++;
        diff[gi] = 255; diff[gi + 1] = 255; diff[gi + 2] = 0; diff[gi + 3] = 255;
      } else {
        diffCount++;
        diff[gi] = 255; diff[gi + 1] = 0; diff[gi + 2] = 0; diff[gi + 3] = 255;
      }
    }
  }

  if (diffPath) fs.writeFileSync(diffPath, encodePng({ width: w, height: h, data: diff }));
  const total = w * h;
  return {
    match: diffCount === 0 && sameSize,
    diffCount,
    totalPixels: total,
    diffPercentage: (diffCount / total) * 100,
    aaIgnored: aaCount,
    reason: !sameSize ? "dimensions differ" : diffCount ? `${diffCount} pixels differ` : null,
  };
}
