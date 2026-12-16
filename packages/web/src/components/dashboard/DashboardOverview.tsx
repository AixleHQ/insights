import { useState } from "react";
import {
  useActiveUsers,
  useDailyStats,
  useOverviewStats,
} from "@/hooks/useApi";
import {
  MetricCard,
  MetricGrid,
  CostTrendChart,
  TopToolsChart,
  ToolInsightsSection,
  WeeklyToolUsageChart,
  RiskAlertsTable,
  type DailyCostData,
  type ToolUsageData,
} from "@/components/dashboard";
import { Card, CardContent } from "@/components/ui/card";
import { ErrorState } from "@/components/ui/error-state";
import { StatCardSkeleton } from "@/components/ui/skeletons";
import { formatTokens, periodLabel } from "@/lib/formatters";
import type { DashboardPeriod } from "@/lib/types";
import { isCurrentMonth } from "@/lib/dashboardUtils";

// Active Members intentionally uses a fixed rolling window, not the month filter,
// so the number stays stable while users explore historical months.
const ACTIVE_USERS_WINDOW_DAYS = 7;

type DashboardOverviewProps = {
  orgId: string;
  projectId?: string;
  period: DashboardPeriod;
};

// Team-tab Dashboard (AIX-719 → Aixle Insights screens). Composes the shared
// components/dashboard blocks in the order the Figma mockup lays them out:
// KPI totals → Usage by tool → Risk Alerts → Cost Trend →
// Top Tools → Tool Insights. All data is real API via TanStack Query.
export function DashboardOverview({ orgId, projectId, period }: DashboardOverviewProps) {
  const isAllTime = period.type === "all_time";
  // AIX-496: the Cost Trend chart keeps its own trailing 7/30-day window, which
  // should cross into the previous month when the current month is selected. Only
  // historical months stay clamped to the calendar month.
  const isCurrentMonthSelected = period.type === "month" && isCurrentMonth(period.value);
  const dailyStatsPeriod = isCurrentMonthSelected ? undefined : period;

  const {
    data: stats,
    isLoading: isLoadingStats,
    isError: isErrorStats,
    refetch: refetchStats,
  } = useOverviewStats(orgId, projectId, period);
  const { data: activeUsersData } = useActiveUsers(orgId, projectId, ACTIVE_USERS_WINDOW_DAYS);
  const {
    data: dailyData,
    isLoading: isLoadingDaily,
    isError: isErrorDaily,
    refetch: refetchDaily,
  } = useDailyStats(orgId, dailyStatsPeriod, 30, isAllTime ? "month" : undefined, projectId);

  const chartData: DailyCostData[] =
    dailyData?.data?.map((d) => ({
      date: d.date,
      cost: d.cost_usd,
      events: d.event_count,
    })) || [];

  const toolUsage: ToolUsageData[] =
    dailyData?.tool_breakdown?.map((t) => ({
      tool_name: t.tool_name,
      event_count: t.event_count,
      total_cost: t.cost_usd,
    })) || [];

  const [toolInsightsDays, setToolInsightsDays] = useState(30);

  const totalTokensIn = stats?.total_tokens_in ?? 0;
  const totalTokensOut = stats?.total_tokens_out ?? 0;

  if (projectId && !isLoadingStats && !stats?.total_events) {
    return (
      <div className="flex h-64 items-center justify-center rounded-lg border border-dashed text-sm text-muted-foreground">
        {projectId === "none"
          ? "No unattributed events in this period."
          : "No data for the selected project in this period."}
      </div>
    );
  }

  return (
    <div className="space-y-6">
      {isErrorStats ? (
        <Card>
          <CardContent className="py-6">
            <ErrorState
              title="Could not load stats"
              description="Something went wrong fetching the dashboard metrics."
              onRetry={() => refetchStats()}
            />
          </CardContent>
        </Card>
      ) : (
        <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-4 xl:!grid-cols-4">
          {isLoadingStats ? (
            <>
              <StatCardSkeleton showDescription />
              <StatCardSkeleton showDescription />
              <StatCardSkeleton showDescription />
              <StatCardSkeleton showDescription />
            </>
          ) : (
            <>
              <MetricCard
                label="Total Events"
                value={stats?.total_events ?? 0}
                format="number"
                subtitle={periodLabel(period)}
              />
              <MetricCard
                label="Total Costs"
                value={stats?.total_cost_usd ?? 0}
                format="currency"
                subtitle={periodLabel(period)}
              />
              <MetricCard
                label="Risk Alerts"
                value={stats?.risk_alerts ?? 0}
                format="number"
                subtitle={`${formatTokens(totalTokensIn)} In · ${formatTokens(totalTokensOut)} Out`}
              />
              <MetricCard
                label="Active Members"
                value={activeUsersData?.active_users ?? 0}
                format="number"
                subtitle={`Last ${ACTIVE_USERS_WINDOW_DAYS} days`}
              />
            </>
          )}
        </MetricGrid>
      )}

      <WeeklyToolUsageChart orgId={orgId} projectId={projectId} externalPeriod={period} />

      <RiskAlertsTable orgId={orgId} projectId={projectId} period={period} />

      <CostTrendChart
        data={chartData}
        isLoading={isLoadingDaily}
        isError={isErrorDaily}
        onRetry={() => refetchDaily()}
        allTime={isAllTime}
        monthScoped={period.type === "month" && !isCurrentMonthSelected}
      />

      <TopToolsChart
        data={toolUsage}
        isLoading={isLoadingDaily}
        isError={isErrorDaily}
        onRetry={() => refetchDaily()}
        periodDesc={periodLabel(period)}
      />

      <ToolInsightsSection
        orgId={orgId}
        days={toolInsightsDays}
        onDaysChange={setToolInsightsDays}
        projectId={projectId}
      />
    </div>
  );
}
