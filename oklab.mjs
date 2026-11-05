// Oklab (Björn Ottosson, 2020): sRGB -> linear -> LMS -> Oklab; deltaE is the
// Euclidean distance in that space (~perceptually uniform, 1.0 = black↔white).
export const srgbToLinear = (c) => {
  c /= 255;
  return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
};

export const linearToOklab = (r, g, b) => {
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
};

export const pixelToOklab = (data, i) => {
  const a = data[i + 3] / 255;
  // composite over white so transparent diffs can't hide
  const r = srgbToLinear(data[i] * a + 255 * (1 - a));
  const g = srgbToLinear(data[i + 1] * a + 255 * (1 - a));
  const b = srgbToLinear(data[i + 2] * a + 255 * (1 - a));
  return linearToOklab(r, g, b);
};

export const deltaE = (p, q) => {
  const dL = p[0] - q[0], da = p[1] - q[1], db = p[2] - q[2];
  return Math.sqrt(dL * dL + da * da + db * db);
};
