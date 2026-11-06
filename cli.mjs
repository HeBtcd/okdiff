#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { compare } from "./compare.mjs";

const args = process.argv.slice(2);
if (!args.length || args.includes("--help") || args.includes("-h")) {
  console.log(`usage: okdiff <a.png|dirA> <b.png|dirB> [--diff-dir dir|-o diff.png] [--threshold 0.1] [--antialiasing] [--json]
  Oklab deltaE pixel differ. threshold is deltaE units (1.0 = black vs white; ~0.02 ≈ one JND).
  --antialiasing  detect and exclude AA residue (odiff semantics; default off)
  dirs pair PNGs by file stem; orphans count as failure.
  exit: 0 every compared pair within threshold · 1 a pair exceeds it · 2 usage/IO error`);
  process.exit(args.length ? 0 : 2);
}

const pos = [], flags = {};
for (let i = 0; i < args.length; i++)
  if (args[i].startsWith("-")) flags[args[i]] = args[i + 1]?.startsWith("-") || args[i + 1] === undefined ? true : args[++i];
  else pos.push(args[i]);

const [a, b] = pos;
if (!a || !b || !fs.existsSync(a) || !fs.existsSync(b)) {
  console.error("okdiff: two existing inputs required");
  process.exit(2);
}

const opts = {
  threshold: Number(flags["--threshold"] ?? 0.1),
  antialiasing: Boolean(flags["--antialiasing"]),
};
const pngs = (p) =>
  fs.statSync(p).isDirectory()
    ? fs.readdirSync(p).filter((f) => f.toLowerCase().endsWith(".png")).map((f) => path.join(p, f))
    : [p];
const stem = (p) => path.basename(p).replace(/\.png$/i, "");
const A = new Map(pngs(a).map((p) => [stem(p), p]));
const B = new Map(pngs(b).map((p) => [stem(p), p]));
const diffDir = flags["--diff-dir"];
if (diffDir) fs.mkdirSync(diffDir, { recursive: true });

let ok = true, results = [];
for (const k of [...A.keys()].filter((k) => !B.has(k))) { console.error(`orphan  ${k}.png — only in ${a}`); ok = false; }
for (const k of [...B.keys()].filter((k) => !A.has(k))) { console.error(`orphan  ${k}.png — only in ${b}`); ok = false; }

try {
  for (const [k, pa] of A) {
    const pb = B.get(k);
    if (!pb) continue;
    const out = diffDir ? path.join(diffDir, `${k}.png`) : flags["-o"] ?? flags["--out"];
    const r = compare(pa, pb, out, opts);
    results.push({ stem: k, ...r });
    if (!flags["--json"])
      console.log(`${r.match ? "match" : "DIFF "}  ${k}  ${r.diffCount}/${r.totalPixels} px (${r.diffPercentage.toFixed(2)}%)` +
        (r.aaIgnored ? `  ${r.aaIgnored} aa` : "") + (r.reason ? `  ${r.reason}` : ""));
    if (!r.match) ok = false;
  }
} catch (e) {
  console.error(`okdiff: ${e.message}`);
  process.exit(2);
}
if (flags["--json"]) console.log(JSON.stringify(results.length === 1 ? results[0] : results));
process.exit(ok ? 0 : 1);