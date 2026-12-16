import { useState, useMemo } from "react";
import {
  Bar,
  BarChart,
  CartesianGrid,
  ResponsiveContainer,
  XAxis,
  YAxis,
} from "recharts";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
} from "@/components/ui/chart";
import type { ChartConfig } from "@/components/ui/chart";
import { ChartSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import { cn, getToolColor, getSeriesColor, humanizeToolName } from "@/lib/utils";
import { getModelDisplayName } from "@/lib/model-names";
import { useDailyByTool, useDailyByModel, useMemberDailyByTool, useMemberDailyByModel } from "@/hooks/useApi";
import type { DailyByToolOpts, DailyByToolResponse, DailyByModelResponse } from "@/hooks/useApi";
import type { DashboardPeriod } from "@/lib/types";
import { currentMonth, formatWeekRange, getLast12Months } from "@/lib/dashboardUtils";
import { formatBucketDate } from "@/lib/display-timezone";
import { formatCount } from "@/lib/formatters";
import { RangeSegmentedControl } from "./RangeSegmentedControl";
import { MEMBER_PERIOD_LABELS, type MemberPeriod } from "./memberPeriods";

type GroupBy = "tool" | "model";

const GROUP_BY_OPTIONS = [
  { value: "tool", label: "Tool" },
  { value: "model", label: "Model" },
] as const;

// Member dashboard window → stats query. Buckets keep the bar count readable: days for a
// week, weeks for 30/90 days, months over all time (Figma Personal View "Usage by tool").
const MEMBER_PERIOD_QUERY: Record<MemberPeriod, Omit<DailyByToolOpts, "projectId" | "enabled">> = {
  "7d": { days: 7, period: "day" },
  "30d": { days: 30, period: "week" },
  "90d": { days: 90, period: "week" },
  all_time: { allTime: true, period: "month" },
};

interface WeeklyToolUsageChartProps {
  orgId: string;
  projectId?: string;
  // "tool" (default) groups by coding tool (stats/daily_by_tool); "model" groups by model
  // (stats/daily_by_model). The member view ignores it and owns a Tool | Model toggle.
  groupBy?: GroupBy;
  // When present, the chart pulls this member's own usage (spec §3.4) via the per-member
  // endpoints instead of the org-wide ones. Org path is unchanged when absent.
  userId?: string;
  // Member view: the page's period (shared with the KPI cards) and its event total for the
  // "N Events · Last 30 days" subtitle. The member view has no month picker of its own.
  memberPeriod?: MemberPeriod;
  totalEvents?: number;
  externalPeriod?: DashboardPeriod;
  className?: string;
  // Full-screen chart pages put the title in the page header (Figma Usage Breakdown), so the
  // card drops its own header row.
  hideHeader?: boolean;
  selectedMonth?: string;
  onMonthChange?: (month: string) => void;
}

// "Other" is always the provider-other gray; tools take their provider hue, models a tier shade.
function seriesColor(key: string, keys: string[], byModel: boolean): string {
  if (key === OTHER_SERIES_KEY) return "var(--color-chart-provider-other)";
  return byModel ? getSeriesColor(key, keys) : getToolColor(key);
}

// Figma shows at most four series: the three largest over the window plus a gray "Other".
const MAX_NAMED_SERIES = 3;
const OTHER_SERIES_KEY = "Other";

export function WeeklyToolUsageChart({ orgId, projectId, groupBy: groupByProp = "tool", userId, memberPeriod = "30d", totalEvents, externalPeriod, className, hideHeader = false, selectedMonth: selectedMonthProp, onMonthChange }: WeeklyToolUsageChartProps) {
  // Usage is grouped by tool (stats/daily_by_tool) or model (stats/daily_by_model); the chart
  // shape is identical, only the series keys differ.
  const [internalMonth, setInternalMonth] = useState(currentMonth);

  const months = useMemo(() => getLast12Months(), []);

  const isMember = !!userId;
  const [memberGroupBy, setMemberGroupBy] = useState<GroupBy>("tool");
  const groupBy = isMember ? memberGroupBy : groupByProp;

  const controlled = !!externalPeriod || isMember;
  const isAllTime = isMember ? memberPeriod === "all_time" : externalPeriod?.type === "all_time";

  const selectedMonth = selectedMonthProp ?? internalMonth;
  const setSelectedMonth = onMonthChange ?? setInternalMonth;

  const opts = useMemo((): DailyByToolOpts => {
    if (isMember) return { ...MEMBER_PERIOD_QUERY[memberPeriod], projectId };
    if (externalPeriod?.type === "all_time") return { allTime: true, period: "month", projectId };
    const month = externalPeriod?.value ?? selectedMonth;
    return { period: "week", month, projectId };
  }, [isMember, memberPeriod, externalPeriod, selectedMonth, projectId]);

  const byModel = groupBy === "model";

  const orgToolQuery = useDailyByTool(orgId, { ...opts, enabled: !isMember && !byModel });
  const orgModelQuery = useDailyByModel(orgId, { ...opts, enabled: !isMember && byModel });
  const memberToolQuery = useMemberDailyByTool(orgId, userId ?? "", { ...opts, enabled: isMember && !byModel });
  const memberModelQuery = useMemberDailyByModel(orgId, userId ?? "", { ...opts, enabled: isMember && byModel });
  const { data: toolData, isLoading, isError, refetch } = isMember
    ? byModel
      ? memberModelQuery
      : memberToolQuery
    : byModel
      ? orgModelQuery
      : orgToolQuery;

  const bucket = opts.period ?? "week";

  const { keys, chartData, chartConfig } = useMemo(() => {
    const formatLabel = (dateStr: string) =>
      bucket === "month"
        ? formatBucketDate(dateStr, { month: "short", year: "numeric" })
        : bucket === "day"
          ? formatBucketDate(dateStr, { month: "short", day: "numeric" })
          : formatWeekRange(dateStr);

    const allSeries: string[] = (byModel
      ? (toolData as DailyByModelResponse | undefined)?.models
      : (toolData as DailyByToolResponse | undefined)?.tools) ?? [];
    const rows = (toolData?.data ?? []) as Record<string, unknown>[];
    const valueOf = (row: Record<string, unknown>, key: string) => Number(row[key] ?? 0) || 0;

    // Rank series by their total over the window; everything past the top three folds into
    // "Other" so the legend and the bar groups stay readable (Figma Usage Breakdown).
    // A server-side "Other" bucket always sorts last, as in the Figma legend.
    const ranked = [...allSeries].sort(
      (a, b) =>
        Number(a === OTHER_SERIES_KEY) - Number(b === OTHER_SERIES_KEY) ||
        rows.reduce((s, r) => s + valueOf(r, b), 0) - rows.reduce((s, r) => s + valueOf(r, a), 0)
    );
    const folds = ranked.length > MAX_NAMED_SERIES + 1;
    const named = folds ? ranked.slice(0, MAX_NAMED_SERIES) : ranked;
    const folded = folds ? ranked.slice(MAX_NAMED_SERIES) : [];
    const series = folds ? [...named, OTHER_SERIES_KEY] : named;

    const data = rows.map((row) => {
      const out: Record<string, unknown> = { ...row, dateLabel: formatLabel(String(row.date)) };
      if (folds) {
        folded.forEach((k) => delete out[k]);
        out[OTHER_SERIES_KEY] = folded.reduce((s, k) => s + valueOf(row, k), 0);
      }
      return out;
    });
    const config: ChartConfig = {};
    series.forEach((key) => {
      config[key] = {
        label: byModel ? getModelDisplayName(key) : key === OTHER_SERIES_KEY ? key : humanizeToolName(key),
        color: seriesColor(key, series, byModel),
      };
    });
    // Weeks with every series at zero are an empty period, not a chart with a legend and no bars.
    const hasValues = rows.some((row) => allSeries.some((k) => valueOf(row, k) > 0));
    return { keys: series, chartData: hasValues ? data : [], chartConfig: config };
  }, [toolData, bucket, byModel]);

  // Chart Color System: tools take their provider's hue, models a shade of it (by tier). The
  // full model list is passed so two versions of one tier stay distinguishable.
  const colorOf = (key: string) => seriesColor(key, keys, byModel);
  const labelOf = (key: string) =>
    byModel ? getModelDisplayName(key) : key === OTHER_SERIES_KEY ? key : humanizeToolName(key);

  return (
    <Card className={cn("col-span-full", className)}>
      {!hideHeader && (
      <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
        {isMember ? (
          // Figma Personal View: "Usage by tool" + "N Events · <page period>", Tool | Model.
          <div className="space-y-1">
            <CardTitle className="text-base font-medium">
              {byModel ? "Usage by model" : "Usage by tool"}
            </CardTitle>
            <CardDescription>
              {[
                totalEvents !== undefined ? `${formatCount(totalEvents)} Events` : null,
                memberPeriod === "all_time" ? "All time" : `Last ${MEMBER_PERIOD_LABELS[memberPeriod]}`,
              ].filter(Boolean).join(" · ")}
            </CardDescription>
          </div>
        ) : (
          <CardTitle className="text-base font-medium">
            {isAllTime ? "Monthly Usage" : "Weekly Usage"}
          </CardTitle>
        )}
        <div className="flex items-center gap-2">
          {isMember && (
            <RangeSegmentedControl
              value={memberGroupBy}
              options={GROUP_BY_OPTIONS}
              onChange={setMemberGroupBy}
              aria-label="Group usage by"
            />
          )}
          {!controlled && (
            <Select value={selectedMonth} onValueChange={setSelectedMonth}>
              <SelectTrigger className="h-8 w-36 text-xs">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {months.map((m) => (
                  <SelectItem key={m.value} value={m.value} className="text-xs">
                    {m.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          )}
        </div>
      </CardHeader>
      )}
      <CardContent>
        {isError ? (
          <div className="flex h-[280px] items-center justify-center">
            <ErrorState
              compact
              title="Could not load chart"
              description="Something went wrong fetching the data."
              onRetry={() => refetch()}
            />
          </div>
        ) : isLoading ? (
          <ChartSkeleton height={280} />
        ) : chartData.length === 0 ? (
          <div className="flex h-[280px] items-center justify-center text-sm text-muted-foreground">
            No data for this period.
          </div>
        ) : (
          <ChartContainer config={chartConfig} className="h-[280px] w-full">
            <ResponsiveContainer width="100%" height="100%">
              <BarChart data={chartData} margin={{ top: 10, right: 10, left: 0, bottom: 0 }}>
                <CartesianGrid strokeDasharray="3 3" className="stroke-chart-grid" vertical={false} />
                <XAxis
                  dataKey="dateLabel"
                  tickLine={false}
                  axisLine={false}
                  tickMargin={8}
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                />
                <YAxis
                  tickLine={false}
                  axisLine={false}
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                  width={40}
                />
                <ChartTooltip
                  content={
                    <ChartTooltipContent
                      formatter={(value, name) => (
                        <span className="flex items-center gap-2">
                          <span
                            className="size-2 rounded-full"
                            style={{ backgroundColor: colorOf(name as string) }}
                          />
                          <span>
                            {labelOf(name as string)}: {value}
                          </span>
                        </span>
                      )}
                    />
                  }
                />
                {keys.map((key) => (
                  <Bar key={key} dataKey={key} fill={colorOf(key)} radius={[4, 4, 0, 0]} />
                ))}
              </BarChart>
            </ResponsiveContainer>
          </ChartContainer>
        )}
      </CardContent>
      {!isError && !isLoading && chartData.length > 0 && (
        // Legend under a divider, centered, square swatches (Figma chart chrome).
        <ul className="flex flex-wrap items-center justify-center gap-x-4 gap-y-1 border-t px-6 pt-4 text-xs text-muted-foreground">
          {keys.map((key) => (
            <li key={key} className="flex items-center gap-1.5">
              <span aria-hidden className="size-2 rounded-[1px]" style={{ backgroundColor: colorOf(key) }} />
              {labelOf(key)}
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}
