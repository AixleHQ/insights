import { Bar, BarChart, Cell, ResponsiveContainer, XAxis, YAxis } from "recharts";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
} from "@/components/ui/chart";
import type { ChartConfig } from "@/components/ui/chart";
import { ChartSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import type { ToolModelStat } from "@/lib/types";
import { formatCost, truncateModelName } from "@/lib/formatters";
import { getModelDisplayName } from "@/lib/model-names";
import { getModelColor } from "@/lib/chart-colors";

interface ToolModelCostChartProps {
  models: ToolModelStat[];
  isLoading: boolean;
  isError?: boolean;
  onRetry?: () => void;
}

const chartConfig = {
  costUsd: {
    label: "Cost",
    color: "var(--color-chart-money-estimate)",
  },
} satisfies ChartConfig;

function modelLabel(model: ToolModelStat): string {
  return getModelDisplayName(model.name, model.displayName);
}

export function ToolModelCostChart({ models, isLoading, isError, onRetry }: ToolModelCostChartProps) {
  const top = [...models].sort((a, b) => b.costUsd - a.costUsd).slice(0, 10);
  const shownModels = top.map((m) => m.name);
  // Each bar takes its model's shade of the provider hue (Chart Color System).
  const chartData = top.map((m) => ({
    id: m.name,
    name: truncateModelName(modelLabel(m)),
    costUsd: m.costUsd,
    color: getModelColor(m.name, shownModels),
  }));

  const barHeight = 28;
  const minHeight = 120;
  const chartHeight = Math.max(minHeight, chartData.length * barHeight);

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="text-base font-medium">Cost by Model</CardTitle>
      </CardHeader>
      <CardContent>
        {isError ? (
          <div className="flex h-[120px] items-center justify-center">
            <ErrorState
              compact
              title="Could not load chart"
              description="Something went wrong fetching the data."
              onRetry={onRetry}
            />
          </div>
        ) : isLoading ? (
          <ChartSkeleton variant="bars" barCount={4} />
        ) : chartData.length === 0 ? (
          <div className="flex h-[120px] items-center justify-center text-sm text-muted-foreground">
            No model data for this period.
          </div>
        ) : (
          // height is data-driven — can't use a static Tailwind class here
          <ChartContainer config={chartConfig} className="w-full" style={{ height: chartHeight }}>
            <ResponsiveContainer width="100%" height="100%">
              <BarChart
                data={chartData}
                layout="vertical"
                margin={{ top: 0, right: 60, left: 0, bottom: 0 }}
              >
                <XAxis type="number" hide />
                <YAxis
                  dataKey="name"
                  type="category"
                  tickLine={false}
                  axisLine={false}
                  tick={{ fill: "var(--color-chart-axis)", fontSize: 11 }}
                  width={180}
                />
                <ChartTooltip
                  content={
                    <ChartTooltipContent
                      formatter={(value) => formatCost(value as number)}
                    />
                  }
                />
                <Bar
                  dataKey="costUsd"
                  radius={[0, 4, 4, 0]}
                  maxBarSize={20}
                  label={{
                    position: "right",
                    formatter: (v: number) => formatCost(v),
                    fill: "currentColor",
                    fontSize: 11,
                  }}
                >
                  {chartData.map((d) => (
                    <Cell key={d.id} fill={d.color} />
                  ))}
                </Bar>
              </BarChart>
            </ResponsiveContainer>
          </ChartContainer>
        )}
      </CardContent>
    </Card>
  );
}
