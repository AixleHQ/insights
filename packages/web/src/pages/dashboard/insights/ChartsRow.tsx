import { useState } from "react";
import { ArrowRight } from "lucide-react";
import { Area, Bar, BarChart, Cell, ComposedChart, Line, LineChart, ResponsiveContainer, XAxis, YAxis } from "recharts";
import { Card, CardContent } from "@/components/ui/card";
import { ErrorState } from "@/components/ui/error-state";
import { Skeleton } from "@/components/ui/skeleton";
import { cn, getToolColor, getSeriesColor, humanizeToolName } from "@/lib/utils";
import { getModelDisplayName } from "@/lib/model-names";
import { formatCost, formatCount, formatEventDate, formatMonthLabel, formatTokens } from "@/lib/formatters";
import { axisWidthForLabels, countTicks, dateTicks, niceTicks } from "@/lib/chartTicks";
import type { BillingModelSlice, BillingTrendPoint, CostCommitPoint, TokensByProviderResponse } from "@/lib/types";

const CHART_HEIGHT = 132;

// Shared shell so all three Charts-row cards are the exact same size: compact title, an
// optional toggle + the expand arrow on the right, a fixed-height sparkline, and a single
// legend line at the bottom. The detail (axes, tables, calibration, KPIs) lives in the
// modal opened by the arrow, mirroring the prototype.
function ChartMiniCard({
  title,
  subtitle,
  toggle,
  onExpand,
  children,
  legend,
}: {
  title: string;
  subtitle?: string;
  toggle?: React.ReactNode;
  onExpand: () => void;
  children: React.ReactNode;
  legend: React.ReactNode;
}) {
  return (
    <Card className="gap-3 pt-4 pb-3">
      <div className="flex items-center justify-between gap-2 px-4">
        <div>
          <p className="text-base font-medium">{title}</p>
          {subtitle && <p className="text-xs text-muted-foreground">{subtitle}</p>}
        </div>
        <div className="flex items-center gap-2">
          {toggle}
          <button
            type="button"
            aria-label={`Open ${title} full report`}
            onClick={onExpand}
            className="text-muted-foreground transition-colors hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring rounded"
          >
            <ArrowRight className="size-4" />
          </button>
        </div>
      </div>
      <CardContent className="px-4">
        <div style={{ height: CHART_HEIGHT }}>{children}</div>
      </CardContent>
      <div className="flex flex-wrap items-center gap-x-4 gap-y-1 border-t px-4 pt-3 text-xs text-muted-foreground">
        {legend}
      </div>
    </Card>
  );
}

function LegendDot({ color }: { color: string }) {
  return <span className="size-2 rounded-[1px]" style={{ backgroundColor: color }} />;
}

// Compact date axis shared by the time-series minis: gray ticks, no lines (Figma chart chrome).
// `--chart-*` are the runtime tokens; the `--color-chart-*` aliases exist only inside Tailwind's
// `@theme inline`, so they do not resolve in SVG fill/stroke.
const AXIS_TICK = { fill: "var(--chart-axis)", fontSize: 10 };
// Must be a plain function returning the <XAxis> element, not a component: Recharts 2 finds
// axes by scanning the chart's direct children for XAxis/YAxis, so a wrapper component
// (<MiniDateAxis />) is never registered and the date axis silently renders nothing.
function miniDateAxis(labels: string[]) {
  return (
    <XAxis
      dataKey="dateLabel"
      tickLine={false}
      axisLine={{ stroke: "var(--chart-grid)" }}
      tick={AXIS_TICK}
      tickMargin={6}
      height={22}
      // Explicit first / middle / last ticks: the default thinning dropped every label at 132px.
      ticks={dateTicks(labels)}
      interval={0}
      padding={{ left: 24, right: 24 }}
    />
  );
}

function Pill<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: { value: T; label: string; disabled?: boolean; title?: string }[];
  onChange: (v: T) => void;
}) {
  return (
    <div role="tablist" className="inline-flex items-center gap-1 rounded-full border bg-muted/40 p-0.5">
      {options.map((o) => {
        const active = o.value === value;
        return (
          <button
            key={o.value}
            type="button"
            role="tab"
            aria-selected={active}
            disabled={o.disabled}
            title={o.title}
            onClick={() => !o.disabled && onChange(o.value)}
            className={cn(
              "rounded-full px-2.5 py-0.5 text-xs font-medium transition-colors",
              o.disabled
                ? "cursor-not-allowed text-muted-foreground/40"
                : active
                  ? "bg-primary text-primary-foreground"
                  : "text-muted-foreground hover:text-foreground"
            )}
          >
            {o.label}
          </button>
        );
      })}
    </div>
  );
}

// ---- Cost trend (compact) ----------------------------------------------------------------

export function CostTrendMini({
  data,
  asOf,
  isLoading,
  onExpand,
}: {
  data: BillingTrendPoint[];
  asOf?: string | null;
  isLoading?: boolean;
  onExpand: () => void;
}) {
  const billedTotal = data.reduce((s, p) => s + p.billed_cost_usd, 0);
  const usageTotal = data.reduce((s, p) => s + p.derived_cost_usd, 0);
  const seatsTotal = data.reduce((s, p) => s + (p.fixed_cost_usd ?? 0), 0);
  // Billed is real only through the invoice watermark (as_of). Past it, drop the Billed point
  // to null so the green line ends and only the AI-usage estimate continues (spec §2.2).
  const chartData = data.map((p) => ({
    dateLabel: formatEventDate(p.date),
    billed: asOf != null && p.date > asOf ? null : p.billed_cost_usd,
    usage: p.derived_cost_usd,
    seats: p.fixed_cost_usd ?? 0,
  }));

  // Size the Y axis to the longest formatted tick so large amounts ($1.2M) are not clipped.
  const maxValue = Math.max(0, ...chartData.flatMap((p) => [p.billed ?? 0, p.usage, p.seats]));
  const yAxisWidth = Math.max(64, formatCost(maxValue).length * 7 + 12);

  return (
    <ChartMiniCard
      title="Cost trend"
      onExpand={onExpand}
      legend={
        <>
          <span className="flex items-center gap-1.5">
            <LegendDot color="var(--chart-money-billed)" /> Billed{" "}
            <span className="font-medium text-foreground tabular-nums">{formatCost(billedTotal)}</span>
          </span>
          <span className="flex items-center gap-1.5">
            <LegendDot color="var(--chart-money-estimate)" /> AI usage{" "}
            <span className="font-medium text-foreground tabular-nums">{formatCost(usageTotal)}</span>
          </span>
          {seatsTotal > 0 && (
            <span className="flex items-center gap-1.5">
              <LegendDot color="var(--chart-money-seats)" /> Seats{" "}
              <span className="font-medium text-foreground tabular-nums">{formatCost(seatsTotal)}</span>
            </span>
          )}
        </>
      }
    >
      {isLoading ? (
        <Skeleton className="h-full w-full" />
      ) : (
        <ResponsiveContainer width="100%" height="100%">
          <LineChart data={chartData} margin={{ top: 4, right: 4, left: 4, bottom: 0 }}>
            {miniDateAxis(chartData.map((d) => d.dateLabel))}
            <YAxis
              tickLine={false}
              axisLine={false}
              tick={AXIS_TICK}
              tickFormatter={(value: number) => formatCost(value)}
              width={yAxisWidth}
            />
            <Line type="monotone" dataKey="billed" stroke="var(--chart-money-billed)" strokeWidth={2} dot={false} />
            <Line
              type="monotone"
              dataKey="usage"
              stroke="var(--chart-money-estimate)"
              strokeWidth={2}
              strokeDasharray="5 4"
              dot={false}
            />
            {seatsTotal > 0 && (
              <Line
                type="stepAfter"
                dataKey="seats"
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
      )}
    </ChartMiniCard>
  );
}

// ---- Usage by tool (compact) -------------------------------------------------------------

// Month slots on the X-axis: "Oct", or "Oct 26" when the range spans more than one year.
function monthLabels(months: string[]): string[] {
  const years = new Set(months.map((m) => m.slice(0, 4)));
  return months.map((m) => formatMonthLabel(m, years.size > 1));
}

export function UsageByToolMini({
  tokens,
  models,
  isLoading,
  isError,
  onRetry,
  isModelError,
  onRetryModel,
  onExpand,
}: {
  tokens: TokensByProviderResponse | undefined;
  models: BillingModelSlice[];
  isLoading?: boolean;
  /** Provider-mode request failed: shows the error state with Retry, never the empty state. */
  isError?: boolean;
  onRetry?: () => void;
  isModelError?: boolean;
  onRetryModel?: () => void;
  onExpand: () => void;
}) {
  const [mode, setMode] = useState<"provider" | "model">("provider");

  // Provider view: grouped monthly bars of tokens (tokens_in + tokens_out from usage events), one
  // series per provider. Model view: top models by billed spend, unchanged (billing truth).
  const providerKeys = tokens?.providers ?? [];
  const months = tokens?.data ?? [];
  const labels = monthLabels(months.map((m) => m.month));
  const providerData = months.map((m, i) => ({ monthLabel: labels[i], ...m.providers }));
  const providerLegend = providerKeys.slice(0, 4).map((key) => ({
    key,
    name: humanizeToolName(key),
    value: tokens?.totals[key] ?? 0,
    color: getToolColor(key),
  }));
  const providerEmpty = months.length === 0 || providerKeys.length === 0;

  const modelBars = [...models]
    .sort((a, b) => b.cost_usd - a.cost_usd)
    .slice(0, 6)
    .map((m, _i, shown) => ({
      id: m.model,
      name: getModelDisplayName(m.model),
      value: m.cost_usd,
      color: getSeriesColor(
        m.model,
        shown.map((s) => s.model),
      ),
    }));
  const modelLegend = modelBars.slice(0, 3);

  const failed = mode === "provider" ? isError : isModelError;
  // While loading or failed there is nothing to say: never print an empty-state line for them.
  const legend = isLoading || failed ? null : (
    mode === "provider" ? (
      providerEmpty ? (
        <span>No usage data</span>
      ) : (
        providerLegend.map((p) => (
          <span key={p.key} className="flex items-center gap-1.5">
            <LegendDot color={p.color} /> {p.name}{" "}
            <span className="font-medium text-foreground tabular-nums">{formatTokens(p.value)}</span>
          </span>
        ))
      )
    ) : modelLegend.length === 0 ? (
      <span>No spend this period</span>
    ) : (
      modelLegend.map((b) => (
        <span key={b.id} className="flex items-center gap-1.5">
          <LegendDot color={b.color} /> {b.name}{" "}
          <span className="font-medium text-foreground tabular-nums">{formatCost(b.value)}</span>
        </span>
      ))
    )
  );

  let body: React.ReactNode;
  if (isLoading) {
    body = <Skeleton className="h-full w-full" />;
  } else if (failed) {
    body = (
      <ErrorState
        compact
        title="Could not load usage breakdown"
        description="Something went wrong fetching the data."
        onRetry={mode === "provider" ? onRetry : onRetryModel}
        className="h-full py-0"
      />
    );
  } else if (mode === "provider") {
    body = providerEmpty ? (
      <div className="flex h-full items-center justify-center text-sm text-muted-foreground">No usage data</div>
    ) : (
      <ResponsiveContainer width="100%" height="100%">
        <BarChart data={providerData} margin={{ top: 4, right: 4, left: 0, bottom: 0 }}>
          <XAxis dataKey="monthLabel" tickLine={false} axisLine={false} tick={AXIS_TICK} tickMargin={6} />
          <YAxis
            tickLine={false}
            axisLine={false}
            tick={AXIS_TICK}
            width={40}
            allowDecimals={false}
            tickFormatter={(v: number) => formatTokens(v)}
          />
          {providerKeys.map((key) => (
            <Bar key={key} dataKey={key} fill={getToolColor(key)} radius={[4, 4, 0, 0]} maxBarSize={16} />
          ))}
        </BarChart>
      </ResponsiveContainer>
    );
  } else {
    body = (
      <ResponsiveContainer width="100%" height="100%">
        <BarChart data={modelBars} margin={{ top: 4, right: 4, left: 4, bottom: 4 }}>
          <Bar dataKey="value" radius={[4, 4, 0, 0]} maxBarSize={28}>
            {modelBars.map((b) => (
              <Cell key={b.id} fill={b.color} />
            ))}
          </Bar>
        </BarChart>
      </ResponsiveContainer>
    );
  }

  return (
    <ChartMiniCard
      title={mode === "provider" ? "Usage by provider" : "Usage Breakdown"}
      subtitle={mode === "provider" ? "Tokens per provider" : undefined}
      onExpand={onExpand}
      toggle={
        <Pill
          value={mode}
          onChange={setMode}
          options={[
            { value: "provider", label: "Provider" },
            { value: "model", label: "Model" },
          ]}
        />
      }
      legend={legend}
    >
      {body}
    </ChartMiniCard>
  );
}

// ---- Cost × Commits (compact) ------------------------------------------------------------

export function CostCommitsMini({
  data,
  isLoading,
  onExpand,
}: {
  data: CostCommitPoint[];
  isLoading?: boolean;
  onExpand: () => void;
}) {
  const [series, setSeries] = useState<"commits" | "prs" | "lines">("commits");
  const maxCost = data.reduce((m, p) => Math.max(m, p.cost_usd), 0);
  const costTicks = data.length === 0 ? [] : niceTicks(maxCost);
  // Size the gutter from the labels: sub-cent costs render as `$0.000004` and would clip at 60px.
  const costAxisWidth = axisWidthForLabels(costTicks.map((v) => formatCost(v)), { min: 60 });
  const maxCommits = data.reduce((m, p) => Math.max(m, p.commit_count ?? 0), 0);
  const commitsTotal = data.reduce((s, p) => s + (p.commit_count ?? 0), 0);
  // Plot real values on two independent axes (§2.2): the 0-100 index is explicitly wrong.
  const chartData = data.map((p) => ({
    dateLabel: formatEventDate(p.date),
    cost: p.cost_usd,
    commits: p.commit_count,
  }));

  return (
    <ChartMiniCard
      title="Cost vs Output"
      onExpand={onExpand}
      toggle={
        <Pill
          value={series}
          onChange={setSeries}
          options={[
            { value: "commits", label: "Commits" },
            { value: "prs", label: "PRs", disabled: true, title: "Coming soon" },
            { value: "lines", label: "Lines", disabled: true, title: "Coming soon" },
          ]}
        />
      }
      legend={
        <span className="flex items-center gap-1.5">
          <LegendDot color="var(--color-chart-metric-commits)" /> Commits{" "}
          <span className="font-medium text-foreground tabular-nums">{formatCount(commitsTotal)}</span>
        </span>
      }
    >
      {isLoading ? (
        <Skeleton className="h-full w-full" />
      ) : (
        <ResponsiveContainer width="100%" height="100%">
          <ComposedChart data={chartData} margin={{ top: 4, right: 0, left: 0, bottom: 0 }}>
            <defs>
              <linearGradient id="costCommitMiniGradient" x1="0" y1="0" x2="0" y2="1">
                <stop offset="5%" stopColor="var(--color-chart-metric-commits)" stopOpacity={0.15} />
                <stop offset="95%" stopColor="var(--color-chart-metric-commits)" stopOpacity={0} />
              </linearGradient>
            </defs>
            {miniDateAxis(chartData.map((d) => d.dateLabel))}
            {/* Dual axes as in Figma: dollars left (gray), commit count right (in the series hue). */}
            <YAxis
              yAxisId="cost"
              hide={chartData.length === 0}
              domain={[0, "dataMax"]}
              tickLine={false}
              axisLine={false}
              tick={AXIS_TICK}
              ticks={costTicks}
              interval={0}
              width={costAxisWidth}
              tickFormatter={(v: number) => formatCost(v)}
            />
            <YAxis
              yAxisId="commits"
              hide={chartData.length === 0}
              orientation="right"
              // All-zero counts would give a [0, 0] domain and float the line mid-chart.
              domain={[0, (max: number) => Math.max(max, 1)]}
              allowDecimals={false}
              tickLine={false}
              axisLine={false}
              tick={{ ...AXIS_TICK, fill: "var(--color-chart-metric-commits)" }}
              ticks={chartData.length === 0 ? [] : countTicks(maxCommits)}
              interval={0}
              width={32}
              tickFormatter={(v: number) => formatCount(v)}
            />
            {/* Cost stays green (= billed); the output metric carries the area fill (Figma). */}
            <Area
              yAxisId="commits"
              type="monotone"
              dataKey="commits"
              stroke="var(--color-chart-metric-commits)"
              strokeWidth={2}
              fill="url(#costCommitMiniGradient)"
            />
            <Line yAxisId="cost" type="monotone" dataKey="cost" stroke="var(--color-chart-metric-cost)" strokeWidth={2} dot={false} />
          </ComposedChart>
        </ResponsiveContainer>
      )}
    </ChartMiniCard>
  );
}
