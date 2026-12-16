import { useMemo } from "react";
import { Link } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";
import {
  useBillingByProject,
  useBillingByProvider,
  useBillingByUser,
  useBillingSummary,
  useCommitsByProject,
  useCommitsByUser,
  useCostCommitSeries,
  useLinesByProject,
  useLinesByUser,
  useOverviewStats,
  usePrsByProject,
  usePrsByUser,
} from "@/hooks/useApi";
import { CostCommitOverlayChart } from "@/components/dashboard/CostCommitOverlayChart";
import { outputMetricCopy, type OutputMetric } from "@/lib/output-metrics";
import { MetricCard, MetricGrid } from "@/components/dashboard";
import { RangeSegmentedControl } from "@/components/dashboard/RangeSegmentedControl";
import { formatCost, formatCount, formatTokens } from "@/lib/formatters";
import { periodToDateRange } from "@/lib/dashboardUtils";
import { AppRoutes } from "@/lib/routes";
import type { CostCommitPoint, OverviewStats } from "@/lib/types";
import { ChartDetailHeader } from "./ChartDetailHeader";
import { ChartFilterBar } from "./ChartFilterBar";
import { SpendBreakdownTable } from "./SpendBreakdownTable";
import { useDashboardChartParams, useSetDashboardChartParams } from "./params";

type OutputKpi = { label: string; value: string; hint: string };

// Activity counters only — never money. PRs and Lines come from PR + line-diff ingest
// (AIX-781) and read "—" while the series does not carry them ("Unavailable" when the
// series failed to load). Lines are prefixed "~" when any
// day holds commits past the per-repo stats budget (the total is a floor). The per-unit tiles
// below them are decided in PRD US 20 [AMENDED 2026-11-25] (card #286); see perUnitKpis.
function outputKpis(
  overview: OverviewStats | undefined,
  points: CostCommitPoint[],
  isError: boolean
): OutputKpi[] {
  const tokens = overviewTokens(overview);
  const commits = points.reduce((s, p) => s + (p.commit_count ?? 0), 0);
  const hasPrs = points.some((p) => p.pr_count != null);
  const hasLines = points.some((p) => p.line_count != null);
  const prs = points.reduce((s, p) => s + (p.pr_count ?? 0), 0);
  const lines = points.reduce((s, p) => s + (p.line_count ?? 0), 0);
  const linesPartial = points.some((p) => p.line_partial);
  const missingHint = isError ? "Unavailable" : "No data yet";
  return [
    { label: "Commits", value: formatCount(commits), hint: "All connected repositories" },
    { label: "PRs", value: hasPrs ? formatCount(prs) : "—", hint: hasPrs ? "All PRs, by creation date" : missingHint },
    { label: "Lines", value: hasLines ? `${linesPartial ? "~" : ""}${formatCount(lines)}` : "—", hint: hasLines ? "Changed lines, all commits" : missingHint },
    { label: "Tokens", value: formatTokens(tokens), hint: "Across all providers" },
  ];
}

function overviewTokens(overview: OverviewStats | undefined): number {
  return (
    overview?.total_tokens ??
    (overview ? (overview.total_tokens_in ?? 0) + (overview.total_tokens_out ?? 0) : 0)
  );
}

type PerUnitInput = {
  overview: OverviewStats | undefined;
  overviewReady: boolean;
  /** AI usage (billing/summary `usage_cost_usd`, all providers); null while loading or failed. */
  aiUsage: number | null | undefined;
  points: CostCommitPoint[];
  allTime: boolean;
};

// Bottom row: AI usage and tokens per 1K changed lines and per PR (PRD US 20, 2026-11-25).
// Lines / PRs are the same sums as the top row. "—" for zero or missing denominators and for any
// source still loading or failed; per-1K tiles take "~" when Lines is a floor. In All Time the
// billing endpoints default to 30 days while overview tokens are all-time, so token tiles read "—".
function perUnitKpis({ overview, overviewReady, aiUsage, points, allTime }: PerUnitInput): OutputKpi[] {
  const hasPrs = points.some((p) => p.pr_count != null);
  const hasLines = points.some((p) => p.line_count != null);
  const prs = points.reduce((s, p) => s + (p.pr_count ?? 0), 0);
  const lines = points.reduce((s, p) => s + (p.line_count ?? 0), 0);
  const linesPartial = points.some((p) => p.line_partial);
  const kLines = hasLines && lines > 0 ? lines / 1000 : null;
  const prCount = hasPrs && prs > 0 ? prs : null;
  const tokens = overviewReady && !allTime ? overviewTokens(overview) : null;
  const usage = allTime ? null : aiUsage ?? null;

  const ratio = (num: number | null, den: number | null) => (num == null || den == null ? null : num / den);
  const cost = (v: number | null, partial = false) => (v == null ? "—" : `${partial ? "~" : ""}${formatCost(v)}`);
  const count = (v: number | null, partial = false) =>
    v == null ? "—" : `${partial ? "~" : ""}${formatCount(Math.round(v))}`;

  return [
    { label: "EST. $ per 1K changed lines", value: cost(ratio(usage, kLines), linesPartial), hint: "AI usage ÷ (lines ÷ 1,000)" },
    { label: "Tokens per 1K changed lines", value: count(ratio(tokens, kLines), linesPartial), hint: "Tokens ÷ (lines ÷ 1,000)" },
    { label: "EST. $ per PR", value: cost(ratio(usage, prCount)), hint: "AI usage ÷ PRs" },
    { label: "Tokens per PR", value: count(ratio(tokens, prCount)), hint: "Tokens ÷ PRs" },
  ];
}

// Billing endpoints are owner-only, so the report is guarded here instead of letting every
// billing/* call 403 into "Something went wrong" states that a retry cannot fix.
export function EngineeringOutputPage() {
  const { hasRole } = useOrg();
  if (!hasRole("owner")) {
    return (
      <div className="insights-surface flex flex-col items-center justify-center gap-2 py-16 text-center">
        <h1 className="type-h2 text-foreground">Access Denied</h1>
        <p className="text-muted-foreground">You don't have permission to access this page.</p>
        <Link to={AppRoutes.dashboard} className="text-sm underline">
          Back to dashboard
        </Link>
      </div>
    );
  }
  return <EngineeringOutputReport />;
}

function EngineeringOutputReport() {
  const { currentOrg } = useOrg();
  const orgId = currentOrg?.id || "";
  const { period, projectId, provider, metric: requestedMetric } = useDashboardChartParams();
  const setParams = useSetDashboardChartParams();
  const { start_date, end_date } = periodToDateRange(period);

  const costCommit = useCostCommitSeries(
    orgId,
    projectId ? { type: "project", id: projectId } : undefined,
    start_date,
    end_date,
    provider
  );
  const overview = useOverviewStats(orgId, projectId, period);
  // Spend Breakdown rows (billing/by_user, by_project) are org-wide for the period + provider, so
  // the reconciliation buckets must come from the same scope — a project-scoped summary would make
  // Pooled / Unattributed disagree with the member rows above them.
  const summary = useBillingSummary(orgId, start_date, end_date, undefined, provider);
  // AI usage for the per-unit tiles: project-scoped, never provider-filtered (PRD US 20).
  const aiUsage = useBillingSummary(orgId, start_date, end_date, projectId, undefined);
  const byUser = useBillingByUser(orgId, start_date, end_date, undefined, provider);
  const byProject = useBillingByProject(orgId, start_date, end_date, undefined, provider);
  const commitsByUser = useCommitsByUser(orgId, start_date, end_date);
  const commitsByProject = useCommitsByProject(orgId, start_date, end_date);
  const prsByUser = usePrsByUser(orgId, start_date, end_date);
  const prsByProject = usePrsByProject(orgId, start_date, end_date);
  const linesByUser = useLinesByUser(orgId, start_date, end_date);
  const linesByProject = useLinesByProject(orgId, start_date, end_date);
  const providerList = useBillingByProvider(orgId, start_date, end_date);
  const providerOptions = useMemo(
    () => [...new Set((providerList.data?.data ?? []).map((p) => p.provider))].sort(),
    [providerList.data]
  );

  const points = useMemo(() => costCommit.data?.data ?? [], [costCommit.data]);
  // PRs / Lines light up only when the series carries them (AIX-781); until then the options
  // stay visible but disabled, and a stale ?metric= falls back to Commits.
  const hasPrs = points.some((p) => p.pr_count != null);
  const hasLines = points.some((p) => p.line_count != null);
  const metric: OutputMetric =
    (requestedMetric === "prs" && !hasPrs) || (requestedMetric === "lines" && !hasLines) ? "commits" : requestedMetric;
  const metricOptions = [
    { value: "commits" as const, label: "Commits" },
    { value: "prs" as const, label: "PRs", disabled: !hasPrs, title: hasPrs ? undefined : "No data yet" },
    { value: "lines" as const, label: "Lines", disabled: !hasLines, title: hasLines ? undefined : "No data yet" },
  ];
  const copy = outputMetricCopy(metric);
  const kpis = outputKpis(overview.data, points, costCommit.isError);
  const perUnit = perUnitKpis({
    overview: overview.data,
    overviewReady: !overview.isLoading && !overview.isError && !!overview.data,
    aiUsage: aiUsage.isError ? null : aiUsage.data?.usage_cost_usd,
    points,
    allTime: period.type === "all_time",
  });

  return (
    <div className="insights-surface space-y-6">
      <ChartDetailHeader
        title={copy.title}
        subtitle={copy.description}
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
            value={metric}
            options={metricOptions}
            onChange={(v) => setParams({ metric: v })}
            aria-label="Output metric"
          />
        }
      />
      <CostCommitOverlayChart
        data={points}
        metric={metric}
        hideHeader
        isLoading={costCommit.isLoading}
        isError={costCommit.isError}
        onRetry={() => costCommit.refetch()}
        chartHeight={360}
      />
      <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-4 xl:!grid-cols-4">
        {kpis.map((k) => (
          <MetricCard key={k.label} label={k.label} value={k.value} wrapValue subtitle={k.hint} />
        ))}
      </MetricGrid>
      <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-4 xl:!grid-cols-4">
        {perUnit.map((k) => (
          <MetricCard key={k.label} label={k.label} value={k.value} subtitle={k.hint} />
        ))}
      </MetricGrid>
      <SpendBreakdownTable
        byUser={byUser.data?.data ?? []}
        byProject={byProject.data?.data ?? []}
        commitsByUser={commitsByUser.data?.data ?? []}
        commitsByProject={commitsByProject.data?.data ?? []}
        prsByUser={prsByUser.data?.data}
        prsByProject={prsByProject.data?.data}
        linesByUser={linesByUser.data?.data}
        linesByProject={linesByProject.data?.data}
        unattributedCommits={commitsByUser.data?.unattributed_commits}
        unattributedPrs={prsByUser.data?.unattributed_prs}
        unattributedLines={linesByUser.data?.unattributed_lines}
        noProjectCommits={commitsByProject.data?.no_project_commits}
        noProjectPrs={prsByProject.data?.no_project_prs}
        noProjectLines={linesByProject.data?.no_project_lines}
        summary={summary.data}
        isLoading={byUser.isLoading || byProject.isLoading}
        isError={byUser.isError || byProject.isError}
        onRetry={() => {
          byUser.refetch();
          byProject.refetch();
        }}
      />
    </div>
  );
}
