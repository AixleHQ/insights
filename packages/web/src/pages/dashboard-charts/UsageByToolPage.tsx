import { useMemo } from "react";
import { useOrg } from "@/contexts/OrgContext";
import {
  useActiveTools,
  useBillingByProvider,
  useBillingByModel,
} from "@/hooks/useApi";
import { UsageByToolCard } from "@/pages/dashboard/insights/UsageByToolCard";
import { WeeklyToolUsageChart } from "@/components/dashboard/WeeklyToolUsageChart";
import { formatCount, periodLabel } from "@/lib/formatters";
import { periodToDateRange } from "@/lib/dashboardUtils";
import { cn } from "@/lib/utils";
import { ChartDetailHeader } from "./ChartDetailHeader";
import { ChartFilterBar } from "./ChartFilterBar";
import { useDashboardChartParams, useSetDashboardChartParams, type UsageGroupBy } from "./params";

function GroupByToggle({ value, onChange }: { value: UsageGroupBy; onChange: (v: UsageGroupBy) => void }) {
  const options: { value: UsageGroupBy; label: string }[] = [
    { value: "tool", label: "Tool" },
    { value: "model", label: "Model" },
  ];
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
            onClick={() => onChange(o.value)}
            className={cn(
              "rounded-full px-3 py-1 text-xs font-medium transition-colors",
              active ? "bg-primary text-primary-foreground" : "text-muted-foreground hover:text-foreground"
            )}
          >
            {o.label}
          </button>
        );
      })}
    </div>
  );
}

export function UsageByToolPage() {
  const { currentOrg } = useOrg();
  const orgId = currentOrg?.id || "";
  const { period, projectId, provider, groupBy } = useDashboardChartParams();
  const setParams = useSetDashboardChartParams();
  const { start_date, end_date } = periodToDateRange(period);

  const activeTools = useActiveTools(orgId);
  // Unfiltered providers power the dropdown options; the scoped queries below carry the filters.
  const providerList = useBillingByProvider(orgId, start_date, end_date);
  const byProvider = useBillingByProvider(orgId, start_date, end_date, projectId, provider);
  const byModel = useBillingByModel(orgId, start_date, end_date, projectId, provider);

  const providerOptions = useMemo(
    () => [...new Set((providerList.data?.data ?? []).map((p) => p.provider))].sort(),
    [providerList.data]
  );

  const totalEvents = (activeTools.data?.tools ?? []).reduce((s, t) => s + t.total_events, 0);
  const subtitle = `${formatCount(totalEvents)} Events · ${periodLabel(period)}`;

  // Figma Usage Breakdown: the page title follows the Tool | Model toggle.
  const title = groupBy === "model" ? "Usage by model" : "Usage by tool";

  return (
    <div className="insights-surface space-y-6">
      <ChartDetailHeader
        title={title}
        subtitle={subtitle}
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
          <GroupByToggle value={groupBy} onChange={(v) => setParams({ groupBy: v })} />
        }
      />
      <WeeklyToolUsageChart orgId={orgId} projectId={projectId} groupBy={groupBy} externalPeriod={period} hideHeader />
      <UsageByToolCard
        tools={activeTools.data?.tools ?? []}
        providers={byProvider.data?.data ?? []}
        models={byModel.data?.data ?? []}
        groupBy={groupBy}
        showChart={false}
        isLoading={byProvider.isLoading || byModel.isLoading}
        isError={byProvider.isError || byModel.isError}
        onRetry={() => {
          byProvider.refetch();
          byModel.refetch();
        }}
      />
    </div>
  );
}
