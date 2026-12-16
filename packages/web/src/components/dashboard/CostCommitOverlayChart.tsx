import {
  Area,
  CartesianGrid,
  ComposedChart,
  Line,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { ChartContainer } from "@/components/ui/chart";
import type { ChartConfig } from "@/components/ui/chart";
import { ChartSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import { formatCost, formatCount, formatEventDate } from "@/lib/formatters";
import type { CostCommitPoint } from "@/lib/types";
import { axisWidthForLabels } from "@/lib/chartTicks";
import { cn } from "@/lib/utils";
import { COST_COLOR, OUTPUT_METRICS as METRIC_META, outputMetricCopy, type OutputMetric } from "@/lib/output-metrics";

interface CostCommitOverlayChartProps {
  data: CostCommitPoint[];
  // Output metric on the right axis. Owned by the page (URL param / filter-bar toggle).
  metric?: OutputMetric;
  // The full-screen page renders title + caption in its own header (Figma), so the card hides it.
  hideHeader?: boolean;
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
  chartHeight?: number;
  className?: string;
}

// Cost and the output metric share a day-by-day X axis but live on independent Y axes: dollars
// on the left, the metric on the right. Each axis scales to its own series max from 0, so the
// point where the lines diverge reflects the data, not a shared-scale artefact. The real dollar
// cost and count ride on the original data point (payload[0].payload).
interface TooltipEntry {
  payload?: CostCommitPoint;
}

export function CostCommitTooltip({
  active,
  payload,
  metric = "commits",
}: {
  active?: boolean;
  payload?: TooltipEntry[];
  metric?: OutputMetric;
}) {
  if (!active || !payload || payload.length === 0) return null;
  const point = payload[0]?.payload;
  if (!point) return null;
  const m = METRIC_META[metric];
  const count = Number(point[m.key] ?? 0);

  return (
    <div className="rounded-lg border bg-background px-3 py-2 text-xs shadow-md">
      <div className="mb-1 font-medium">{formatEventDate(point.date)}</div>
      <div className="flex items-center gap-2">
        <span className="size-2 rounded-[1px]" style={{ backgroundColor: COST_COLOR }} />
        <span>Cost: {formatCost(point.cost_usd)}</span>
      </div>
      <div className="flex items-center gap-2">
        <span className="size-2 rounded-[1px]" style={{ backgroundColor: m.color }} />
        <span>
          {m.label}: {formatCount(count)}
        </span>
      </div>
    </div>
  );
}

export function CostCommitOverlayChart({
  data,
  metric = "commits",
  hideHeader = false,
  isLoading,
  isError,
  onRetry,
  chartHeight = 240,
  className,
}: CostCommitOverlayChartProps) {
  const m = METRIC_META[metric];
  const copy = outputMetricCopy(metric);
  const chartConfig = {
    cost_usd: { label: "Cost", color: COST_COLOR },
    metric: { label: m.label, color: m.color },
  } satisfies ChartConfig;

  const chartData = data.map((point) => ({
    ...point,
    metric: Number(point[m.key] ?? 0),
    dateLabel: formatEventDate(point.date),
  }));
  // Widen the cost gutter for long sub-cent labels (`$0.000004`); auto ticks never exceed the max's width.
  const maxCost = chartData.reduce((m, d) => Math.max(m, Number(d.cost_usd) || 0), 0);
  const costAxisWidth = axisWidthForLabels([formatCost(maxCost), formatCost(maxCost / 2)], { min: 64 });
  const gradientId = `costOutputGradient-${metric}`;

  return (
    <Card className={cn(className)}>
      {!hideHeader && (
        <CardHeader className="pb-2">
          <CardTitle className="text-base font-medium">{copy.title}</CardTitle>
          <CardDescription className="text-xs">{copy.description}</CardDescription>
        </CardHeader>
      )}
      <CardContent className={cn(hideHeader && "pt-2")}>
        {isError ? (
          <div className="flex items-center justify-center" style={{ height: chartHeight }}>
            <ErrorState
              compact
              title="Could not load chart"
              description="Something went wrong fetching the data."
              onRetry={onRetry}
            />
          </div>
        ) : isLoading ? (
          <ChartSkeleton height={chartHeight} />
        ) : chartData.length === 0 ? (
          <div className="flex items-center justify-center" style={{ height: chartHeight }}>
            <p className="text-sm text-muted-foreground">No activity for this period.</p>
          </div>
        ) : (
          <ChartContainer config={chartConfig} className="w-full" style={{ height: chartHeight }}>
            <ResponsiveContainer width="100%" height="100%">
              <ComposedChart data={chartData} margin={{ top: 10, right: 8, left: 0, bottom: 0 }}>
                <defs>
                  <linearGradient id={gradientId} x1="0" y1="0" x2="0" y2="1">
                    <stop offset="5%" stopColor={m.color} stopOpacity={0.15} />
                    <stop offset="95%" stopColor={m.color} stopOpacity={0} />
                  </linearGradient>
                </defs>
                <CartesianGrid strokeDasharray="3 3" className="stroke-chart-grid" vertical={false} />
                <XAxis
                  dataKey="dateLabel"
                  tickLine={false}
                  axisLine={false}
                  tickMargin={8}
                  minTickGap={32}
                  interval="preserveStartEnd"
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                />
                <YAxis
                  yAxisId="cost"
                  domain={[0, "dataMax"]}
                  tickLine={false}
                  axisLine={false}
                  tickFormatter={(value: number) => formatCost(value)}
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                  width={costAxisWidth}
                />
                <YAxis
                  yAxisId="metric"
                  orientation="right"
                  // All-zero counts would give a [0, 0] domain and float the line mid-chart.
                  domain={[0, (max: number) => Math.max(max, 1)]}
                  allowDecimals={false}
                  tickLine={false}
                  axisLine={false}
                  tickFormatter={(value: number) => formatCount(value)}
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                  width={44}
                />
                <Tooltip content={<CostCommitTooltip metric={metric} />} cursor={{ strokeDasharray: "3 3" }} />
                <Area
                  yAxisId="metric"
                  type="monotone"
                  dataKey="metric"
                  name={m.label}
                  stroke={m.color}
                  strokeWidth={2}
                  fill={`url(#${gradientId})`}
                />
                <Line
                  yAxisId="cost"
                  type="monotone"
                  dataKey="cost_usd"
                  name="Cost"
                  stroke={COST_COLOR}
                  strokeWidth={2}
                  dot={false}
                />
              </ComposedChart>
            </ResponsiveContainer>
          </ChartContainer>
        )}
      </CardContent>
      {!isError && !isLoading && chartData.length > 0 && (
        <ul className="flex flex-wrap items-center justify-center gap-x-5 gap-y-1 border-t px-6 pt-4 text-xs text-muted-foreground">
          <li className="flex items-center gap-1.5">
            <span aria-hidden className="size-2 rounded-[1px]" style={{ backgroundColor: COST_COLOR }} />
            Cost
          </li>
          <li className="flex items-center gap-1.5">
            <span aria-hidden className="size-2 rounded-[1px]" style={{ backgroundColor: m.color }} />
            {m.label}
          </li>
        </ul>
      )}
    </Card>
  );
}
