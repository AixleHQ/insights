import { useState } from "react";
import { useOrg } from "@/contexts/OrgContext";
import {
  useCurrentUser,
  useMemberDashboardStats,
  useMemberHeatmap,
  useMemberCostProfile,
  useBillingUserDetail,
} from "@/hooks/useApi";
import {
  MetricCard,
  MetricGrid,
  ActivityHeatmap,
  ProjectFilterDropdown,
  MemberPeriodSelect,
  MEMBER_PERIOD_LABELS,
  PersonalOrganizationsSection,
  PersonalProjectsSection,
  PersonalConnectedToolsSection,
  type MemberPeriod,
} from "@/components/dashboard";
import { UsageByToolCard } from "@/pages/dashboard/insights/UsageByToolCard";
import { WeeklyToolUsageChart } from "@/components/dashboard/WeeklyToolUsageChart";
import { ComingSoon } from "@/pages/dashboard/insights/ComingSoon";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { StatCardSkeleton } from "@/components/ui/skeletons";
import { formatTokens, formatPercent, formatPercentage, formatCost } from "@/lib/formatters";
import { memberPeriodToDateRange } from "@/lib/dashboardUtils";

export function MemberDashboard({
  hideHeader = false,
  period: periodProp,
  projectId,
}: {
  hideHeader?: boolean;
  period?: MemberPeriod;
  projectId?: string;
}) {
  const { currentOrg } = useOrg();
  const { data: currentUser, isLoading: isLoadingUser } = useCurrentUser();

  const orgId = currentOrg?.id ?? "";
  const userId = currentUser?.id ?? "";

  // Controlled by OrgDashboard's header when embedded; self-managed standalone.
  const [internalPeriod, setInternalPeriod] = useState<MemberPeriod>("30d");
  const period = periodProp ?? internalPeriod;
  const periodDesc = period === "all_time" ? "All time" : `Last ${MEMBER_PERIOD_LABELS[period]}`;
  const [internalProjectId, setInternalProjectId] = useState<string | undefined>();

  // Reset the standalone project filter when the org changes — a project UUID from
  // the previous org would otherwise be sent under the new org and 404. Embedded mode
  // is handled by the parent (OrgDashboard), which owns the scope there.
  const [prevOrgId, setPrevOrgId] = useState(orgId);
  if (orgId !== prevOrgId) {
    setPrevOrgId(orgId);
    if (!hideHeader) setInternalProjectId(undefined);
  }

  // When hideHeader, parent owns project scope (even when the value is undefined =
  // "All Projects"). Standalone mode manages its own project filter state.
  const resolvedProjectId = hideHeader ? projectId : internalProjectId;

  const { data: stats, isLoading: isLoadingStats } = useMemberDashboardStats(
    orgId,
    userId,
    period,
    resolvedProjectId,
  );
  const { data: heatmapData } = useMemberHeatmap(orgId, userId, resolvedProjectId);
  const { data: costProfile, isLoading: isLoadingCostProfile } = useMemberCostProfile(orgId, userId, period);
  const { start: billingStart, end: billingEnd } = memberPeriodToDateRange(period);
  const userDetail = useBillingUserDetail(orgId, userId, billingStart, billingEnd, resolvedProjectId);

  if (!currentUser && isLoadingUser) {
    return <Skeleton className="h-96 w-full" />;
  }

  // Chart shape (event side) from member stats; the billing-truth table comes from this member's
  // per-provider billing rows — same split as the Team tab's UsageByToolCard.
  const chartTools = (stats?.tool_breakdown ?? []).map((t) => ({
    tool_name: t.tool_name,
    total_events: t.event_count,
    total_cost_usd: t.cost_usd,
    active_users: 1,
  }));

  const totalTokens = (stats?.total_tokens_in ?? 0) + (stats?.total_tokens_out ?? 0);

  // TOTAL COST: Billed is the headline (invoice truth); AI usage + seat sit in the subtitle
  // (§3.1). Fall back to the AI-usage estimate with a Runtime chip when no invoice landed.
  const billed = stats?.billed_cost_usd ?? 0;
  const aiUsage = stats?.total_cost_usd ?? 0;
  const costIsEstimate = billed <= 0 && aiUsage > 0;
  const costValue = costIsEstimate ? aiUsage : billed;
  const costSubtitle = costIsEstimate
    ? "AI-usage estimate · no invoice yet"
    : `AI usage ${formatCost(aiUsage)} · seat —`;

  return (
    <div className="space-y-6">
      {/* When embedded (hideHeader), OrgDashboard's header owns the filter bar so
          the project/period controls sit in the same place as the Team tab. */}
      {!hideHeader && (
        <div className="flex items-center justify-between">
          <div>
            <h1 className="type-h2">My Dashboard</h1>
            <p className="text-sm text-muted-foreground">
              Your personal AI tool usage for {currentOrg?.name || "your organization"}
            </p>
          </div>
          <div className="flex items-center gap-3">
            <ProjectFilterDropdown
              orgId={orgId}
              value={internalProjectId}
              onChange={setInternalProjectId}
            />
            <MemberPeriodSelect value={period} onChange={setInternalPeriod} />
          </div>
        </div>
      )}

      <section id="overview" className="scroll-mt-24">
      <MetricGrid className="lg:grid-cols-4 xl:grid-cols-4">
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
              label="Total events"
              value={stats?.total_events ?? 0}
              format="number"
              trend={
                stats?.events_change_percent
                  ? stats.events_change_percent > 0
                    ? "up"
                    : "down"
                  : "neutral"
              }
              trendValue={
                stats?.events_change_percent
                  ? formatPercent(Math.abs(stats.events_change_percent))
                  : undefined
              }
              description={periodDesc}
            />
            <MetricCard
              label="Total costs"
              value={formatCost(costValue)}
              trend={
                stats?.cost_change_percent
                  ? stats.cost_change_percent > 0
                    ? "up"
                    : "down"
                  : "neutral"
              }
              trendValue={
                stats?.cost_change_percent
                  ? formatPercent(Math.abs(stats.cost_change_percent))
                  : undefined
              }
              subtitle={costSubtitle}
            />
            <MetricCard
              label="Total tokens"
              value={totalTokens}
              format="compact"
              trend={
                stats?.tokens_change_percent
                  ? stats.tokens_change_percent > 0
                    ? "up"
                    : "down"
                  : "neutral"
              }
              trendValue={
                stats?.tokens_change_percent
                  ? formatPercent(Math.abs(stats.tokens_change_percent))
                  : undefined
              }
              description={`${formatTokens(stats?.total_tokens_in ?? 0)} in / ${formatTokens(stats?.total_tokens_out ?? 0)} out · ${formatTokens(stats?.total_cache_read_tokens ?? 0)} cache read / ${formatTokens(stats?.total_cache_write_tokens ?? 0)} cache write`}
            />
            {/* Figma shows Prompt quality here; it stays Commits — the prompt score is a heuristic
                stub (AIX-572/-719), see internal design notes */}
            <MetricCard
              label="Commits"
              value={stats?.commit_count ?? "—"}
              format="number"
              subtitle="PRs, lines — Coming soon"
            />
          </>
        )}
      </MetricGrid>
      </section>

      <section id="cost-profile" className="scroll-mt-24">
        <CostProfileCard profile={costProfile} isLoading={isLoadingCostProfile} />
      </section>

      <section id="activity" className="scroll-mt-24">
      {heatmapData ? (
        <ActivityHeatmap data={heatmapData} />
      ) : (
        <Skeleton className="h-32 w-full" />
      )}
      </section>

      <section id="usage" className="scroll-mt-24 space-y-6">
      <WeeklyToolUsageChart
        orgId={orgId}
        userId={userId}
        projectId={resolvedProjectId}
        memberPeriod={period}
        totalEvents={isLoadingStats ? undefined : stats?.total_events ?? 0}
      />
      <UsageByToolCard
        tools={chartTools}
        providers={userDetail.data?.by_provider ?? []}
        isLoading={isLoadingStats || userDetail.isLoading}
        isError={userDetail.isError}
        onRetry={() => userDetail.refetch()}
        showChart={false}
        periodDesc={MEMBER_PERIOD_LABELS[period]}
      />
      </section>

      <section id="workspace" className="scroll-mt-24 space-y-6">
        <PersonalProjectsSection orgId={orgId} userId={userId} />
        <PersonalOrganizationsSection />
        <PersonalConnectedToolsSection orgId={orgId} userId={userId} period={period} />
      </section>
    </div>
  );
}

// "Your cost profile" (§3.2): the member's efficiency metrics vs the team median. Values are
// self; the median is the only cross-member number exposed (never individual peers).
function CostProfileCard({
  profile,
  isLoading,
}: {
  profile:
    | {
        blended_cost_per_mtok: { value: number | null; team_median: number | null };
        premium_model_share: { value: number | null; team_median: number | null };
        cache_hit_rate: { value: number | null; team_median: number | null };
      }
    | undefined;
  isLoading?: boolean;
}) {
  const metrics = [
    {
      label: "Blended $/MTOK",
      value: profile?.blended_cost_per_mtok.value,
      median: profile?.blended_cost_per_mtok.team_median,
      format: (n: number) => formatCost(n),
    },
    {
      label: "Premium model share",
      value: profile?.premium_model_share.value,
      median: profile?.premium_model_share.team_median,
      format: (n: number) => formatPercent(n),
    },
    {
      label: "Cache-hit rate",
      value: profile?.cache_hit_rate.value,
      median: profile?.cache_hit_rate.team_median,
      format: (n: number) => formatPercentage(n),
    },
  ];

  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="type-h4">Your cost profile</CardTitle>
        <CardDescription className="type-caption">
          Your efficiency vs the team median (members with activity this period)
        </CardDescription>
      </CardHeader>
      <CardContent className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        {metrics.map((m) => (
          <div key={m.label} className="space-y-2 rounded-lg border border-border p-4">
            <div className="type-caption uppercase tracking-wide text-muted-foreground">{m.label}</div>
            {isLoading ? (
              <Skeleton className="h-6 w-20" />
            ) : (
              <div className="type-h3 tabular-nums">
                {m.value != null ? m.format(m.value) : <ComingSoon />}
              </div>
            )}
            <div className="type-caption text-muted-foreground">
              Team median {m.median != null ? m.format(m.median) : "—"}
            </div>
          </div>
        ))}
      </CardContent>
    </Card>
  );
}
