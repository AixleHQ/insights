import type { CostCommitPoint } from "@/lib/types";

export type OutputMetric = "commits" | "prs" | "lines";

// Chart Color System: cost stays green (= billed) on the left axis; the output metric sits on the
// right axis in its own hue — Commits Blue, PRs Violet, Lines Yellow — and carries the 10–15 %
// area fill (Figma Cost vs Output).
export const COST_COLOR = "var(--color-chart-metric-cost)";

export const OUTPUT_METRICS: Record<OutputMetric, { key: keyof CostCommitPoint; label: string; noun: string; color: string }> = {
  commits: { key: "commit_count", label: "Commits", noun: "commit count", color: "var(--color-chart-metric-commits)" },
  prs: { key: "pr_count", label: "PRs", noun: "PR count", color: "var(--color-chart-metric-prs)" },
  lines: { key: "line_count", label: "Lines", noun: "changed lines", color: "var(--color-chart-metric-lines)" },
};

// Title and dual-axis caption for a metric, shared with the full-screen page header.
export function outputMetricCopy(metric: OutputMetric): { title: string; description: string } {
  const m = OUTPUT_METRICS[metric];
  return {
    title: `Cost x ${m.label}`,
    description: `Daily cost in dollars (left axis) against ${m.noun} (right axis). Each axis scales independently from zero, so the shape shows where the two diverge.`,
  };
}

