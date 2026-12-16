// Explicit tick positions for the compact dashboard charts. Recharts' default tick
// thinning (`interval="preserveEnd"`) drops most ticks at the mini-card size, so the minis
// pass explicit ticks and `interval={0}`.

/** Evenly spaced ticks `[0, max/2, max]`, de-duplicated. A zero or invalid max gives `[0]`. */
export function niceTicks(max: number, { integer = false }: { integer?: boolean } = {}): number[] {
  if (!Number.isFinite(max) || max <= 0) return [0];
  const top = integer ? Math.ceil(max) : max;
  const mid = integer ? Math.round(top / 2) : top / 2;
  return Array.from(new Set([0, mid, top]));
}

/** Count axis ticks: integers only, domain floor of 1 so an all-zero series still shows 0 and 1. */
export function countTicks(max: number): number[] {
  return niceTicks(Math.max(Number.isFinite(max) ? max : 0, 1), { integer: true });
}

/** First, middle (3+ points) and last label. Empty input gives `[]`, one point gives one label. */
export function dateTicks(labels: string[]): string[] {
  if (labels.length === 0) return [];
  const picked = labels.length >= 3 ? [labels[0], labels[Math.floor((labels.length - 1) / 2)], labels[labels.length - 1]] : labels;
  return Array.from(new Set(picked));
}

/**
 * Y-axis gutter width (px) sized from the widest tick label, so long labels such as `$0.000004`
 * are not clipped. Estimates from character count (jsdom has no text measurement); `pad` absorbs
 * font differences. Never smaller than `min`; invalid input falls back to `min`.
 */
export function axisWidthForLabels(
  labels: string[],
  { fontSize = 11, min, pad = 8 }: { fontSize?: number; min: number; pad?: number },
): number {
  const longest = labels.reduce((m, l) => Math.max(m, l.length), 0);
  const width = Math.ceil(longest * fontSize * 0.62 + pad);
  return Number.isFinite(width) ? Math.max(width, min) : min;
}
