import { useMemo } from "react";
import { CartesianGrid, Line, LineChart, ResponsiveContainer, XAxis, YAxis } from "recharts";
import { Card, CardContent } from "@/components/ui/card";
import { ChartContainer, ChartTooltip, ChartTooltipContent } from "@/components/ui/chart";
import type { ChartConfig } from "@/components/ui/chart";
import { ChartSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import { formatDateLabel } from "@/lib/dashboardUtils";
import { formatCost, formatPercent } from "@/lib/formatters";
import type { BillingTrendPoint } from "@/lib/types";

export type CostTrendLane = "all" | "billed" | "usage";

const chartConfig = {
  // Colors reference the real --chart-* tokens: the --color-chart-* aliases live in `@theme inline`
  // and are not guaranteed to exist as runtime custom properties, so SVG fill/stroke would not resolve.
  // Chart Color System money lanes: billed green solid, AI usage yellow dashed, seats violet stepped.
  billed: { label: "Billed", color: "var(--chart-money-billed)" },
  usage: { label: "AI usage", color: "var(--chart-money-estimate)" },
  fixed: { label: "Seats", color: "var(--chart-money-seats)" },
} satisfies ChartConfig;

type BilledVsUsageTrendProps = {
  data: BillingTrendPoint[];
  asOf?: string | null;
  // Which lanes to draw. Owned by the page (URL param) so the toggle sits in the filter bar,
  // as in the Figma Cost Trend frame. Seats is part of "All" only.
  lane?: CostTrendLane;
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
  chartHeight?: number;
};

// One "cost" line becomes lanes with different trust: Billed (invoice) is solid, AI usage (token
// estimate) is dashed, Seats (flat plans) is stepped. Calibration = how far the estimate drifts
// from the invoice on days that have both — a quality signal for the rate model, not a spend
// total. Billed and AI usage are never summed (FR-19).
export function BilledVsUsageTrend({
  data,
  asOf,
  lane = "all",
  isLoading,
  isError,
  onRetry,
  chartHeight = 260,
}: BilledVsUsageTrendProps) {
  const chartData = useMemo(
    () =>
      data.map((p) => ({
        date: p.date,
        dateLabel: formatDateLabel(p.date, "day"),
        // Billed is real only through the invoice watermark; null it out afterwards so the
        // solid invoice line ends and only the dashed estimate continues (spec §2.2).
        billed: asOf != null && p.date > asOf ? null : p.billed_cost_usd,
        usage: p.derived_cost_usd,
        fixed: p.fixed_cost_usd ?? 0,
      })),
    [data, asOf]
  );

  // Period totals for the legend, from the same series (no extra request).
  const totals = useMemo(
    () =>
      chartData.reduce(
        (t, p) => ({ billed: t.billed + (p.billed ?? 0), usage: t.usage + p.usage, fixed: t.fixed + p.fixed }),
        { billed: 0, usage: 0, fixed: 0 }
      ),
    [chartData]
  );

  // Y axis width follows the longest formatted tick so large amounts (e.g. $1,200,000.00) are not clipped.
  const yAxisWidth = useMemo(() => {
    const max = chartData.reduce((m, p) => Math.max(m, p.billed ?? 0, p.usage, p.fixed), 0);
    return Math.max(64, formatCost(max).length * 7 + 12);
  }, [chartData]);

  const hasFixed = useMemo(() => data.some((p) => (p.fixed_cost_usd ?? 0) > 0), [data]);

  // Calibration only over days that carry both an invoice and an estimate, so it measures
  // rate drift rather than the trailing invoice lag.
  const calibration = useMemo(() => {
    const both = data.filter((p) => p.billed_cost_usd > 0 && p.derived_cost_usd > 0);
    const billed = both.reduce((s, p) => s + p.billed_cost_usd, 0);
    const usage = both.reduce((s, p) => s + p.derived_cost_usd, 0);
    if (billed === 0) return null;
    return { billed, usage, driftPct: ((usage - billed) / billed) * 100 };
  }, [data]);

  const showBilled = lane === "all" || lane === "billed";
  const showUsage = lane === "all" || lane === "usage";
  const showFixed = hasFixed && lane === "all";
  const legend = [
    showBilled && { key: "billed" as const, total: totals.billed },
    showUsage && { key: "usage" as const, total: totals.usage },
    showFixed && { key: "fixed" as const, total: totals.fixed },
  ].filter((x): x is { key: keyof typeof chartConfig; total: number } => Boolean(x));

  return (
    <Card>
      <CardContent className="pt-2">
        {isError ? (
          <div className="flex items-center justify-center" style={{ height: chartHeight }}>
            <ErrorState
              compact
              title="Could not load trend"
              description="Something went wrong fetching the cost trend."
              onRetry={onRetry}
            />
          </div>
        ) : isLoading ? (
          <ChartSkeleton height={chartHeight} />
        ) : (
          <>
            <ChartContainer config={chartConfig} className="w-full" style={{ height: chartHeight }}>
              <ResponsiveContainer width="100%" height="100%">
                <LineChart data={chartData} margin={{ top: 10, right: 16, left: 0, bottom: 0 }}>
                  <CartesianGrid strokeDasharray="3 3" className="stroke-chart-grid" vertical={false} />
                  <XAxis
                    dataKey="dateLabel"
                    tickLine={false}
                    axisLine={{ stroke: "var(--chart-grid)" }}
                    tickMargin={8}
                    interval="preserveStartEnd"
                    tick={{ fill: "var(--chart-axis)", fontSize: 11 }}
                    className="text-xs text-muted-foreground"
                  />
                  <YAxis
                    tickLine={false}
                    axisLine={false}
                    tickFormatter={(value: number) => formatCost(value)}
                    tick={{ fill: "var(--chart-axis)", fontSize: 11 }}
                    className="text-xs text-muted-foreground"
                    width={yAxisWidth}
                  />
                  <ChartTooltip
                    content={<ChartTooltipContent formatter={(value) => formatCost(value as number)} />}
                  />
                  {showBilled && (
                    <Line
                      type="monotone"
                      dataKey="billed"
                      name="Billed"
                      stroke="var(--chart-money-billed)"
                      strokeWidth={2}
                      dot={false}
                    />
                  )}
                  {showUsage && (
                    <Line
                      type="monotone"
                      dataKey="usage"
                      name="AI usage"
                      stroke="var(--chart-money-estimate)"
                      strokeWidth={2}
                      strokeDasharray="5 4"
                      dot={false}
                    />
                  )}
                  {showFixed && (
                    <Line
                      type="stepAfter"
                      dataKey="fixed"
                      name="Seats"
                      stroke="var(--chart-money-seats)"
                      strokeWidth={2.5}
                      strokeLinecap="round"
                      strokeLinejoin="round"
                      dot={false}
                    />
                  )}
                </LineChart>
              </ResponsiveContainer>
            </ChartContainer>
            {/* Legend with period totals under a divider (Figma Cost Trend). */}
            <ul className="mt-4 flex flex-wrap items-center justify-center gap-x-5 gap-y-1 border-t pt-4 text-xs text-muted-foreground">
              {legend.map(({ key, total }) => (
                <li key={key} className="flex items-center gap-1.5">
                  <span aria-hidden className="size-2 rounded-[1px]" style={{ backgroundColor: chartConfig[key].color }} />
                  {chartConfig[key].label}
                  <span className="font-medium text-foreground tabular-nums">{formatCost(total)}</span>
                </li>
              ))}
            </ul>
            {calibration && (
              <p className="mt-3 text-center type-caption text-muted-foreground">
                Calibration on days with both: AI usage{" "}
                <span className={calibration.driftPct < 0 ? "text-chart-status-success" : "text-chart-status-error"}>
                  {calibration.driftPct >= 0 ? "+" : ""}
                  {formatPercent(calibration.driftPct)}
                </span>{" "}
                vs billed · {formatCost(calibration.usage)} vs {formatCost(calibration.billed)}
              </p>
            )}
          </>
        )}
      </CardContent>
    </Card>
  );
}
