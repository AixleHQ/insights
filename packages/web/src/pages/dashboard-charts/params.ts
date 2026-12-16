import { useCallback } from "react";
import { useSearchParams } from "react-router-dom";
import type { DashboardPeriod } from "@/lib/types";

export type UsageGroupBy = "tool" | "model";
export type CostLane = "all" | "billed" | "usage";
export type OutputMetricParam = "commits" | "prs" | "lines";

export interface DashboardChartParams {
  period: DashboardPeriod;
  projectId?: string;
  provider?: string;
  groupBy: UsageGroupBy;
  // Cost Trend lane toggle (All | Billed | AI Usage).
  lane: CostLane;
  // Cost vs Output metric toggle (Commits | PRs | Lines).
  metric: OutputMetricParam;
}

// Detail pages are reached from the compact Charts row and carry the dashboard's period +
// project selection through the query string, so the numbers match what the card showed.
// The detail page can further narrow by provider and switch the usage grouping (tool / model);
// those also live in the URL so a link reproduces the exact view.
export function useDashboardChartParams(): DashboardChartParams {
  const [params] = useSearchParams();
  const rawPeriod = params.get("period");
  const projectId = params.get("projectId") || undefined;
  const provider = params.get("provider") || undefined;
  const groupBy: UsageGroupBy = params.get("groupBy") === "model" ? "model" : "tool";
  const rawLane = params.get("lane");
  const lane: CostLane = rawLane === "billed" || rawLane === "usage" ? rawLane : "all";
  const rawMetric = params.get("metric");
  const metric: OutputMetricParam = rawMetric === "prs" || rawMetric === "lines" ? rawMetric : "commits";
  const period: DashboardPeriod =
    rawPeriod && rawPeriod !== "all_time" ? { type: "month", value: rawPeriod } : { type: "all_time" };
  return { period, projectId, provider, groupBy, lane, metric };
}

// Mutators that write a single param while preserving the rest of the query string.
export function useSetDashboardChartParams() {
  const [params, setParams] = useSearchParams();

  const update = useCallback(
    (next: Partial<DashboardChartParams>) => {
      const p = new URLSearchParams(params);
      if ("period" in next && next.period) {
        p.set("period", next.period.type === "month" ? next.period.value : "all_time");
      }
      if ("projectId" in next) {
        if (next.projectId) p.set("projectId", next.projectId);
        else p.delete("projectId");
      }
      if ("provider" in next) {
        if (next.provider) p.set("provider", next.provider);
        else p.delete("provider");
      }
      if ("groupBy" in next && next.groupBy) {
        if (next.groupBy === "model") p.set("groupBy", "model");
        else p.delete("groupBy");
      }
      if ("lane" in next && next.lane) {
        if (next.lane === "all") p.delete("lane");
        else p.set("lane", next.lane);
      }
      if ("metric" in next && next.metric) {
        if (next.metric === "commits") p.delete("metric");
        else p.set("metric", next.metric);
      }
      setParams(p, { replace: true });
    },
    [params, setParams]
  );

  return update;
}

export function dashboardChartQuery(period: DashboardPeriod, projectId?: string, provider?: string): string {
  const p = new URLSearchParams();
  p.set("period", period.type === "month" ? period.value : "all_time");
  if (projectId) p.set("projectId", projectId);
  if (provider) p.set("provider", provider);
  return `?${p.toString()}`;
}
