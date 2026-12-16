import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

export type Tier = "invoice" | "fixed" | "runtime" | "gap";

// Trust tiers map onto the Chart Color System money roles (docs/design/chart-colors.md):
// invoice = billed (green), fixed = seats (violet), runtime = AI-usage estimate (yellow),
// gap = neutral untracked (gray). Same colours as the matching chart lanes. Gap text uses
// muted-foreground: Gray/500 is never used as text (Chart Color System rule A4).
const chipClass: Record<Tier, string> = {
  invoice: "bg-chart-money-billed/15 text-chart-money-billed",
  fixed: "bg-chart-money-seats/15 text-chart-money-seats",
  runtime: "bg-chart-money-estimate/15 text-chart-money-estimate",
  gap: "bg-chart-coverage-untracked/15 text-muted-foreground",
};

// Small tier-coloured pill reused across the Insights cards (billing models, sources).
// Colour encodes the trust tier defined by TrustLegend, never the tool/vendor.
export function TierChip({
  tier,
  children,
  className,
}: {
  tier: Tier;
  children: ReactNode;
  className?: string;
}) {
  return (
    <span
      className={cn(
        "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-caption font-medium",
        chipClass[tier],
        className
      )}
    >
      <span className="size-1.5 rounded-[2px] bg-current" />
      {children}
    </span>
  );
}
