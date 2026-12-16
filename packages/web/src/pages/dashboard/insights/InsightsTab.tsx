import { useState } from "react";
import { useNavigate } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";
import { MetricCard, MetricGrid } from "@/components/dashboard";
import { StatCardSkeleton } from "@/components/ui/skeletons";
import {
  useBillingByModel,
  useBillingByProvider,
  useTokensByProvider,
  useBillingCoverageByConnector,
  useBillingHealth,
  useBillingTrend,
  useConnectors,
  useCostCommitSeries,
  useOrgRiskAlerts,
  useOverviewStats,
} from "@/hooks/useApi";
import { formatCost, formatCostBasisBreakdown, formatCount, formatPercentage, periodLabel } from "@/lib/formatters";
import { formatDistanceToNow, humanizeToolName } from "@/lib/utils";
import type { BillingSummary, DashboardPeriod } from "@/lib/types";
import { periodToDateRange } from "@/lib/dashboardUtils";
import { CostTrendMini, UsageByToolMini, CostCommitsMini } from "./ChartsRow";
import { BillingModelsCard } from "./BillingModelsCard";
import { SourcesCard } from "./SourcesCard";
import { InvoiceAttributionCard } from "./InvoiceAttributionCard";
import { TokenEconomicsCard } from "./TokenEconomicsCard";
import { RiskActivityTable } from "./RiskActivityTable";
import { BillingMetricDialog, type BillingMetric } from "./BillingMetricDialog";
import { AppRoutes } from "@/lib/routes";
import { dashboardChartQuery } from "@/pages/dashboard-charts/params";

const LIVE_WINDOW_MS = 15 * 60 * 1000;

type InsightsTabProps = {
  orgId: string;
  summary: BillingSummary | undefined;
  isLoading: boolean;
  projectId?: string;
  period?: DashboardPeriod;
  provider?: string;
};

// Team dashboard tab, laid out per the Oct 28 Figma Team frame (AIX-877): KPIs, charts row,
// billing models, (Subscriptions & Seats slot), sources, billing attribution, token economics,
// risk alerts. Section headings are visually hidden — each card carries its own title.
export function InsightsTab({ orgId, summary, isLoading, projectId, period, provider }: InsightsTabProps) {
  // Billing hooks scope by date range; stats hooks scope by projectId + period.
  const { start_date, end_date } = period ? periodToDateRange(period) : { start_date: undefined, end_date: undefined };

  const overview = useOverviewStats(orgId, projectId, period);
  const trend = useBillingTrend(orgId, start_date, end_date, projectId, provider);
  const byProvider = useBillingByProvider(orgId, start_date, end_date, projectId, provider);
  const { hasRole } = useOrg();
  const connectors = useConnectors(orgId, { enabled: hasRole("owner") });
  const tokensByProvider = useTokensByProvider(orgId, start_date, end_date, projectId, provider);
  const byModel = useBillingByModel(orgId, start_date, end_date, projectId, provider);
  const health = useBillingHealth(orgId, start_date, end_date, projectId, provider);
  const coverageByConnector = useBillingCoverageByConnector(orgId, start_date, end_date, projectId, provider);
  const costCommit = useCostCommitSeries(
    orgId,
    projectId ? { type: "project", id: projectId } : undefined,
    start_date,
    end_date,
    provider
  );
  const riskAlerts = useOrgRiskAlerts(orgId, projectId, period);

  const [metric, setMetric] = useState<BillingMetric | null>(null);
  // Render-pure clock for the Live badge: captured once per mount, refreshed on remount/refetch.
  const [mountedAt] = useState(() => Date.now());
  const navigate = useNavigate();
  const chartQuery = period ? dashboardChartQuery(period, projectId, provider) : "";

  // usage_cost_usd / accrued_cost_usd land in a later backend task. Until then Usage falls
  // back to the derived (token) estimate and Accrued shows a placeholder: never a made-up
  // number, and Billed and Usage are never summed into one figure (FR-19).
  const usageValue = summary?.usage_cost_usd ?? summary?.derived_cost_usd;
  const hasAccrued = summary?.accrued_cost_usd != null;
  // Aixle Flow cost is part of AI usage (an estimate); say how much, and on which basis.
  const partnerUsd = summary?.partner_usage_cost_usd ?? 0;
  const baseUsageSubtitle = summary?.usage_cost_usd != null ? "Pay-per-token estimate" : "Live estimate";
  const usageSubtitle =
    partnerUsd > 0 ? (
      <span className="whitespace-normal">
        {[`incl. ${formatCost(partnerUsd)} Aixle Flow`, ...formatCostBasisBreakdown(summary?.partner_cost_by_basis)].join(" · ")}
      </span>
    ) : (
      baseUsageSubtitle
    );

  // Billed-through label: the end of the selected window (honest, derived from the period),
  // matching the mockup's "Through <date>" caption. All-time has no bounded end.
  const billedThroughSubtitle =
    period == null || period.type === "all_time"
      ? "Vendor invoice · arrives with a lag"
      : end_date != null
        ? `Through ${new Date(`${end_date}T00:00:00`).toLocaleDateString("en-US", { month: "short", day: "numeric" })}`
        : "Vendor invoice · arrives with a lag";

  // Total events runs on the same period selector; the mockup shows the window label
  // (e.g. "All time") rather than the token split.
  // Figma shows "Live · last event 2m ago": derived from the freshest connector event (real
  // data, no new endpoint). Within LIVE_WINDOW_MS the dot is green; older reads "Last event …".
  const lastEventAt = (connectors.data ?? [])
    .map((c) => c.lastEventAt ?? c.last_event_at ?? null)
    .filter((d): d is string => d != null)
    .sort()
    .at(-1);
  const isLive = lastEventAt != null && mountedAt - new Date(lastEventAt).getTime() < LIVE_WINDOW_MS;
  const eventsSubtitle =
    lastEventAt == null ? (
      period ? periodLabel(period) : "All time"
    ) : (
      <span className="inline-flex items-center gap-1.5">
        {isLive && <span aria-hidden className="size-1.5 rounded-full bg-chart-status-success" />}
        {isLive ? "Live · last event " : "Last event "}
        {formatDistanceToNow(lastEventAt)}
      </span>
    );

  // Risk KPI context: what share of events were actually scanned for secrets/PII. Alerts
  // only have meaning against a scanned denominator (matches the Risk alerts table).
  const riskRows = riskAlerts.data ?? [];
  const scannedTotal = riskRows.reduce((s, r) => s + (r.scanned ?? 0), 0);
  const eventsTotal = riskRows.reduce((s, r) => s + (r.totalEvents ?? r.eventCount ?? 0), 0);
  const scannedShare = eventsTotal > 0 ? scannedTotal / eventsTotal : null;
  const riskSubtitle =
    scannedShare != null ? `Scored on ${formatPercentage(scannedShare)} of events` : "Secret and PII detection";

  return (
    <div className="space-y-6">
      <section id="period-totals" className="scroll-mt-24 space-y-4">
        <h2 className="sr-only">Period totals</h2>
        {isLoading ? (
          <>
            <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-4 xl:!grid-cols-4">
              {Array.from({ length: 4 }).map((_, i) => (
                <StatCardSkeleton key={i} />
              ))}
            </MetricGrid>
            <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-2 xl:!grid-cols-2">
              {Array.from({ length: 2 }).map((_, i) => (
                <StatCardSkeleton key={i} />
              ))}
            </MetricGrid>
          </>
        ) : (
          <>
            {/* Figma Team › Overview KPIs: four money tiles, then Events + Risk alerts. */}
            <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-4 xl:!grid-cols-4">
              <MetricCard
                label="Billed · provider"
                value={formatCost(summary?.billed_cost_usd ?? 0)}
                subtitle={billedThroughSubtitle}
                onClick={() => setMetric("billed")}
              />
              <MetricCard
                label="AI usage"
                value={formatCost(usageValue ?? 0)}
                subtitle={usageSubtitle}
                onClick={() => setMetric("usage")}
              />
              <MetricCard
                label="Accrued · not invoiced"
                value={hasAccrued ? formatCost(summary!.accrued_cost_usd!) : "—"}
                subtitle={hasAccrued ? "Consumed, not yet invoiced" : "Awaiting accrual data"}
              />
              <MetricCard
                label="Coverage · by project"
                value={summary?.coverage_by_project != null ? formatPercentage(summary.coverage_by_project) : "—"}
                subtitle="Of invoice attributed"
                onClick={() => setMetric("coverage")}
              />
            </MetricGrid>
            <MetricGrid className="!grid-cols-1 sm:!grid-cols-2 lg:!grid-cols-2 xl:!grid-cols-2">
              <MetricCard
                label="Events"
                value={overview.data != null ? formatCount(overview.data.total_events) : "—"}
                subtitle={eventsSubtitle}
                onClick={() => setMetric("events")}
              />
              <MetricCard
                label="Risk alerts"
                value={overview.data != null ? formatCount(overview.data.risk_alerts) : "—"}
                subtitle={riskSubtitle}
                onClick={() => setMetric("risk")}
              />
            </MetricGrid>
          </>
        )}
        {(() => {
          const unattributed = summary?.unattributed_cost_usd ?? 0;
          const pooled = summary?.unattributed_by_bucket?.__Pooled__ ?? 0;
          if (unattributed + pooled <= 0) return null;
          return (
            <p className="type-caption text-muted-foreground">
              Providers: {provider ? humanizeToolName(provider) : "All Providers"} · Some spend can&apos;t be tied to
              a person or project yet — see Sources &amp; Billing attribution below for the unattributed share.
            </p>
          );
        })()}
      </section>

      <section id="charts" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Charts</h2>
        <div className="grid gap-4 lg:grid-cols-3">
          <CostTrendMini
            data={trend.data?.data ?? []}
            asOf={trend.data?.as_of}
            isLoading={trend.isLoading}
            onExpand={() => navigate(`${AppRoutes.dashboardCharts.costTrend}${chartQuery}`)}
          />
          <UsageByToolMini
            tokens={tokensByProvider.data}
            models={byModel.data?.data ?? []}
            isLoading={tokensByProvider.isLoading || byModel.isLoading}
            isError={tokensByProvider.isError}
            onRetry={() => void tokensByProvider.refetch()}
            isModelError={byModel.isError}
            onRetryModel={() => void byModel.refetch()}
            onExpand={() => navigate(`${AppRoutes.dashboardCharts.usageByTool}${chartQuery}`)}
          />
          <CostCommitsMini
            data={costCommit.data?.data ?? []}
            isLoading={costCommit.isLoading}
            onExpand={() => navigate(`${AppRoutes.dashboardCharts.engineeringOutput}${chartQuery}`)}
          />
        </div>
      </section>

      <section id="billing-models" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Billing models</h2>
        <BillingModelsCard summary={summary} providers={byProvider.data?.data ?? []} />
      </section>

      {/* Subscriptions & Seats sits here in the Figma Team frame — AIX-878, not in this ticket. */}

      <section id="sources-coverage" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Sources</h2>
        <SourcesCard
          connectors={connectors.data ?? []}
          providers={byProvider.data?.data ?? []}
          coverage={coverageByConnector.data?.data ?? []}
          health={health.data?.sources}
          isLoading={connectors.isLoading}
        />
      </section>

      <section id="attribution" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Billing attribution</h2>
        <InvoiceAttributionCard summary={summary} />
      </section>

      <section id="economics" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Token economics</h2>
        <TokenEconomicsCard summary={summary} />
      </section>

      <section id="risk-alerts" className="scroll-mt-24 space-y-3">
        <h2 className="sr-only">Risk alerts</h2>
        <div className="grid gap-4">
          <RiskActivityTable
            rows={riskAlerts.data ?? []}
            isLoading={riskAlerts.isLoading}
            isError={riskAlerts.isError}
            onRetry={() => riskAlerts.refetch()}
          />
        </div>
      </section>

      <BillingMetricDialog
        metric={metric}
        onOpenChange={(open) => !open && setMetric(null)}
        summary={summary}
        overview={overview.data}
        providers={byProvider.data?.data ?? []}
        health={health.data}
      />
    </div>
  );
}
