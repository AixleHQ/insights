import { useState } from "react";
import {
  Area,
  AreaChart,
  CartesianGrid,
  ResponsiveContainer,
  XAxis,
  YAxis,
} from "recharts";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
} from "@/components/ui/chart";
import type { ChartConfig } from "@/components/ui/chart";
import { ChartSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import { RangeSegmentedControl } from "@/components/dashboard/RangeSegmentedControl";
import {
  chartTickInterval,
  formatDateLabel,
  projectScopeLabel,
  sliceCostTrendWindow,
} from "@/lib/dashboardUtils";
import { formatCost } from "@/lib/formatters";
import { cn } from "@/lib/utils";

export interface DailyCostData {
  date: string;
  cost: number;
  events: number;
}

interface CostTrendChartProps {
  data: DailyCostData[];
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
  allTime?: boolean;
  monthScoped?: boolean;
  projectId?: string;
  projects?: { id: string; name: string }[];
  className?: string;
}

type TimeRange = "7d" | "30d";

const COST_TREND_RANGE_OPTIONS = [
  { value: "7d" as const, label: "7 days" },
  { value: "30d" as const, label: "30 days" },
];

const chartConfig = {
  // Event-derived cost is the AI-usage estimate: yellow, always dashed (Chart Color System).
  cost: {
    label: "Cost",
    color: "var(--color-chart-money-estimate)",
  },
  events: {
    label: "Events",
    color: "var(--color-chart-provider-other)",
  },
} satisfies ChartConfig;


export function CostTrendChart({
  data,
  isLoading,
  isError,
  onRetry,
  allTime = false,
  monthScoped = false,
  projectId,
  projects,
  className,
}: CostTrendChartProps) {
  const [timeRange, setTimeRange] = useState<TimeRange>("7d");

  const windowDays = timeRange === "7d" ? 7 : 30;
  const filteredData = allTime
    ? data
    : sliceCostTrendWindow(data, windowDays, { monthScoped });
  const formattedData = filteredData.map((item) => ({
    ...item,
    dateLabel: formatDateLabel(item.date, allTime ? "month" : "day"),
  }));

  const totalCost = filteredData.reduce((sum, item) => sum + item.cost, 0);
  const avgCost = filteredData.length > 0 ? totalCost / filteredData.length : 0;
  const avgLabel = allTime ? `${formatCost(avgCost)}/mo` : `${formatCost(avgCost)}/day`;
  const tickInterval = chartTickInterval(formattedData.length);
  const showEveryTick = tickInterval === 0;
  const scopeLabel = projects ? projectScopeLabel(projectId, projects, "Cost data") : undefined;

  return (
    <Card className={cn("col-span-full lg:col-span-2", className)}>
      <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
        <div>
          <CardTitle className="text-base font-medium">Cost Trend</CardTitle>
          <CardDescription className="text-xs">
            {scopeLabel && `${scopeLabel} · `}Total: {formatCost(totalCost)} · Avg: {avgLabel}
          </CardDescription>
        </div>
        {!allTime && (
          <RangeSegmentedControl
            value={timeRange}
            options={COST_TREND_RANGE_OPTIONS}
            onChange={setTimeRange}
            aria-label="Cost trend time range"
          />
        )}
      </CardHeader>
      <CardContent>
        {isError ? (
          <div className="flex h-[200px] items-center justify-center">
            <ErrorState
              compact
              title="Could not load chart"
              description="Something went wrong fetching the data."
              onRetry={onRetry}
            />
          </div>
        ) : isLoading ? (
          <ChartSkeleton height={200} />
        ) : (
          <ChartContainer config={chartConfig} className="h-[200px] w-full">
            <ResponsiveContainer width="100%" height="100%">
              <AreaChart data={formattedData} margin={{ top: 10, right: 16, left: 0, bottom: 0 }}>
                <defs>
                  <linearGradient id="costGradient" x1="0" y1="0" x2="0" y2="1">
                    <stop offset="5%" stopColor="var(--color-chart-money-estimate)" stopOpacity={0.15} />
                    <stop offset="95%" stopColor="var(--color-chart-money-estimate)" stopOpacity={0} />
                  </linearGradient>
                </defs>
                <CartesianGrid strokeDasharray="3 3" className="stroke-chart-grid" vertical={false} />
                <XAxis
                  dataKey="dateLabel"
                  tickLine={false}
                  axisLine={false}
                  tickMargin={8}
                  interval={tickInterval}
                  minTickGap={8}
                  padding={showEveryTick ? { left: 0, right: 12 } : undefined}
                  className="text-xs text-muted-foreground"
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                />
                <YAxis
                  tickLine={false}
                  axisLine={false}
                  tickFormatter={(value) => `$${value}`}
                  className="text-xs text-muted-foreground"
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                  width={50}
                />
                <ChartTooltip
                  content={
                    <ChartTooltipContent
                      formatter={(value, name) =>
                        name === "cost" ? formatCost(value as number) : value
                      }
                    />
                  }
                />
                <Area
                  type="monotone"
                  dataKey="cost"
                  stroke="var(--color-chart-money-estimate)"
                  strokeWidth={2}
                  strokeDasharray="5 4"
                  fill="url(#costGradient)"
                />
              </AreaChart>
            </ResponsiveContainer>
          </ChartContainer>
        )}
      </CardContent>
    </Card>
  );
}
