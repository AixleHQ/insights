import { useMemo } from "react";
import { useOrg } from "@/contexts/OrgContext";
import { useBillingTrend, useBillingByProvider } from "@/hooks/useApi";
import { BilledVsUsageTrend } from "@/components/dashboard/BilledVsUsageTrend";
import { RangeSegmentedControl } from "@/components/dashboard/RangeSegmentedControl";
import { periodToDateRange } from "@/lib/dashboardUtils";
import { ChartDetailHeader } from "./ChartDetailHeader";
import { ChartFilterBar } from "./ChartFilterBar";
import { useDashboardChartParams, useSetDashboardChartParams } from "./params";

// Figma Cost Trend: All | Billed | AI Usage. Seats is drawn only under All.
const LANE_OPTIONS = [
  { value: "all" as const, label: "All" },
  { value: "billed" as const, label: "Billed" },
  { value: "usage" as const, label: "AI Usage" },
];

export function CostTrendPage() {
  const { currentOrg } = useOrg();
  const orgId = currentOrg?.id || "";
  const { period, projectId, provider, lane } = useDashboardChartParams();
  const setParams = useSetDashboardChartParams();
  const { start_date, end_date } = periodToDateRange(period);

  const trend = useBillingTrend(orgId, start_date, end_date, projectId, provider);
  const providerList = useBillingByProvider(orgId, start_date, end_date);
  const providerOptions = useMemo(
    () => [...new Set((providerList.data?.data ?? []).map((p) => p.provider))].sort(),
    [providerList.data]
  );

  return (
    <div className="insights-surface space-y-6">
      <ChartDetailHeader
        title="Cost Trend"
        subtitle="Metered only. Solid is the invoice; dashed is the token estimate ahead of it"
        filters={
          <ChartFilterBar
            orgId={orgId}
            period={period}
            onPeriodChange={(p) => setParams({ period: p })}
            projectId={projectId}
            onProjectChange={(v) => setParams({ projectId: v })}
            provider={provider}
            providerOptions={providerOptions}
            onProviderChange={(v) => setParams({ provider: v })}
          />
        }
        controls={
          <RangeSegmentedControl
            value={lane}
            options={LANE_OPTIONS}
            onChange={(v) => setParams({ lane: v })}
            aria-label="Trend series"
          />
        }
      />
      <BilledVsUsageTrend
        data={trend.data?.data ?? []}
        asOf={trend.data?.as_of}
        lane={lane}
        isLoading={trend.isLoading}
        isError={trend.isError}
        onRetry={() => trend.refetch()}
        chartHeight={420}
      />
    </div>
  );
}
