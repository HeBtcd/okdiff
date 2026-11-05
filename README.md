# okdiff

Oklab deltaE pixel differ — same consumption surface as `odiff-bin`, perceptual metric inside, zero dependencies (Node ≥18, `node:zlib` only).

## API

```js
import { compare } from "okdiff";

const r = await compare("a.png", "b.png", "diff.png", {
  threshold: 0.1,        // deltaE units: 1.0 = black↔white, ~0.02 ≈ one JND
  antialiasing: true,    // detect & exclude AA residue (odiff semantics; default off)
});
// → { match, diffCount, totalPixels, diffPercentage, aaIgnored, reason }
```

`a`/`b` may be paths or PNG `Buffer`s. `diffPath` may be `null`. The diff image is pixelmatch-style: grayscale base, red = diff, yellow = excluded AA.

## CLI

```
okdiff <a.png|dirA> <b.png|dirB> [--diff-dir dir|-o diff.png] [--threshold 0.1] [--antialiasing] [--json]
```

Directories pair PNGs by file stem; orphans fail. Exit 0 all within threshold, 1 any exceeds, 2 usage/IO.

## What differs from odiff

| | odiff | okdiff |
|---|---|---|
| metric | YIQ weighted Euclidean | Oklab deltaE (perceptually uniform) |
| `threshold` unit | YIQ distance | deltaE |
| AA model | YIQ luminance | Oklab L (same pixelmatch algorithm) |
| `reason` | odiff's strings | `dimensions differ` / `N pixels differ` / `null` |

Same result shape (`match`, `diffCount`, `diffPercentage`, `reason`), same `antialiasing` option, same red/yellow diff-image convention — a drop-in for `require("odiff-bin").compare` call sites that want perceptual distance.

## Tests

```
npm test
```

9 laws: codec round-trip, black↔white deltaE=1, identity, single-pixel diff, sub-threshold nudge, chroma-only diff, AA exclusion semantics (odiff flag), dimension honesty, loud refusal on unsupported PNGs.
