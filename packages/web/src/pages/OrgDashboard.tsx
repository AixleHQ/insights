import { useMemo, useState } from "react";
import { useSearchParams, Link } from "react-router-dom";
import { Download } from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useBillingSummary, useBillingByProvider, useProjects } from "@/hooks/useApi";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { ViewerDashboardEmptyState } from "@/components/dashboard/ViewerDashboardEmptyState";
import { getViewerStatus } from "@/lib/dashboardRoles";
import {
  ProjectFilterDropdown,
  MemberPeriodSelect,
  SectionNav,
  ConnectDataPrompt,
  type MemberPeriod,
  type SectionNavItem,
} from "@/components/dashboard";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { MemberDashboard } from "@/pages/MemberDashboard";
import { InsightsTab } from "@/pages/dashboard/insights/InsightsTab";
import { TrustLegend } from "@/pages/dashboard/insights/TrustLegend";
import { type DashboardPeriod } from "@/lib/types";
import { getLast12Months, periodToDateRange } from "@/lib/dashboardUtils";
import { AppRoutes } from "@/lib/routes";
import { cn, humanizeToolName } from "@/lib/utils";

// Compact segmented pill toggle matching the prototype's Team/Personal control:
// a rounded track with a filled active segment. Rendered as tabs for a11y.
function PillToggle<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: { label: string; value: T }[];
  onChange: (v: T) => void;
}) {
  return (
    <div role="tablist" className="inline-flex items-center gap-1 rounded-full border bg-muted/40 p-1">
      {options.map((opt) => {
        const active = opt.value === value;
        return (
          <button
            key={opt.value}
            type="button"
            role="tab"
            aria-selected={active}
            onClick={() => onChange(opt.value)}
            className={cn(
              "rounded-full px-4 py-1 text-sm font-medium transition-colors",
              active
                ? "bg-primary text-primary-foreground shadow-sm"
                : "text-muted-foreground hover:text-foreground"
            )}
          >
            {opt.label}
          </button>
        );
      })}
    </div>
  );
}

function PeriodSelector({
  value,
  onChange,
}: {
  value: DashboardPeriod;
  onChange: (p: DashboardPeriod) => void;
}) {
  const months = useMemo(() => getLast12Months(), []);
  const selectValue = value.type === "all_time" ? "all_time" : value.value;

  return (
    <Select
      value={selectValue}
      onValueChange={(v) =>
        onChange(v === "all_time" ? { type: "all_time" } : { type: "month", value: v })
      }
    >
      <SelectTrigger className="w-44">
        <SelectValue />
      </SelectTrigger>
      <SelectContent>
        <SelectItem value="all_time">All time</SelectItem>
        {months.map((m) => (
          <SelectItem key={m.value} value={m.value}>
            {m.label}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

// Provider (vendor) filter for the Team tab — the real control that replaced the old
// disabled "All Sources" stub. Options come from the org's own provider spend; selecting
// one narrows the whole Team dashboard to that vendor's billing rows (summary, attribution,
// trend, model economics). Event/risk KPIs stay org-wide (tool_events carry no provider).
function ProviderSelect({
  value,
  options,
  onChange,
}: {
  value: string | undefined;
  options: string[];
  onChange: (v: string | undefined) => void;
}) {
  return (
    <Select value={value ?? "all"} onValueChange={(v) => onChange(v === "all" ? undefined : v)}>
      <SelectTrigger className="w-40" aria-label="Provider filter">
        <SelectValue placeholder="All Providers" />
      </SelectTrigger>
      <SelectContent>
        <SelectItem value="all">All Providers</SelectItem>
        {options.map((p) => (
          <SelectItem key={p} value={p}>
            {humanizeToolName(p)}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

// Right-edge section navigator anchors. Ids must match the section wrappers in
// InsightsTab (Team) and MemberDashboard (Personal).
const TEAM_SECTIONS: SectionNavItem[] = [
  { id: "period-totals", label: "Overview" },
  { id: "charts", label: "Charts" },
  { id: "billing-models", label: "Billing models" },
  { id: "sources-coverage", label: "Sources" },
  { id: "attribution", label: "Billing attribution" },
  { id: "economics", label: "Token economics" },
  { id: "risk-alerts", label: "Risk alerts" },
];

const PERSONAL_SECTIONS: SectionNavItem[] = [
  { id: "overview", label: "Overview" },
  { id: "cost-profile", label: "Cost profile" },
  { id: "activity", label: "Events" },
  { id: "usage", label: "Usage by tool" },
  { id: "workspace", label: "Projects & tools" },
]

const DEFAULT_TEAM_PERIOD: DashboardPeriod = { type: "all_time" };

// FLOW-60: viewers get an empty state before the body mounts, so the billing hooks
// (403 for non-owners) are never called and the Personal tab is never rendered.
export function OrgDashboard() {
  const { currentOrg, currentRole } = useOrg();
  const { data: projects, isLoading: projectsLoading } = useProjects(currentOrg?.id || "");
  const viewerStatus = getViewerStatus({ orgRole: currentRole, projects, projectsLoading });

  if (viewerStatus === "loading") {
    return (
      <div className="space-y-6" data-testid="dashboard-loading">
        <Skeleton className="h-8 w-48" />
        <Skeleton className="h-64 w-full" />
      </div>
    );
  }
  if (viewerStatus === "viewer") return <ViewerDashboardEmptyState />;
  return <OrgDashboardContent />;
}

function OrgDashboardContent() {
  const { currentOrg, hasRole } = useOrg();
  const [searchParams, setSearchParams] = useSearchParams();

  const [selectedProjectId, setSelectedProjectId] = useState<string | undefined>();
  const [selectedPeriod, setSelectedPeriod] = useState<DashboardPeriod>(DEFAULT_TEAM_PERIOD);
  const [selectedProvider, setSelectedProvider] = useState<string | undefined>();
  const [personalPeriod, setPersonalPeriod] = useState<MemberPeriod>("30d");
  const [personalProjectId, setPersonalProjectId] = useState<string | undefined>();

  const orgId = currentOrg?.id || "";
  const { data: projects } = useProjects(orgId);

  // AIX-843: only org owners and project owners see the Team tab.
  const isOrgOwner = hasRole("owner");
  const ownedProjects = isOrgOwner
    ? (projects ?? [])
    : (projects?.filter((p) => p.currentUserRole === "owner") ?? []);
  // canSeeTeamTab stays true while projects are loading to avoid flicker for org owners.
  const canSeeTeamTab = isOrgOwner || projects === undefined || ownedProjects.length > 0;
  const activeTab: "team" | "personal" =
    !canSeeTeamTab ? "personal" : ((searchParams.get("tab") as "team" | "personal") ?? "team");

  // AIX-843: non-org-owners must always scope to a project — default to their first
  // owned project when nothing is explicitly selected so stats requests never hit 403.
  const effectiveProjectId = !isOrgOwner && !selectedProjectId && ownedProjects.length > 0
    ? ownedProjects[0].id
    : selectedProjectId;

  // Switching orgs must clear a project picked under the previous org (AIX-530).
  const [prevOrgId, setPrevOrgId] = useState(orgId);
  if (orgId !== prevOrgId) {
    setPrevOrgId(orgId);
    setSelectedProjectId(undefined);
    setSelectedProvider(undefined);
    setPersonalProjectId(undefined);
  }

  const { start_date, end_date } = periodToDateRange(selectedPeriod);
  const summary = useBillingSummary(orgId, start_date, end_date, effectiveProjectId, selectedProvider);

  // Provider dropdown options come from the org's unfiltered provider spend over the period,
  // so the list is the vendors that actually have billing rows (never a hardcoded roster). Project-scoped
  // when a project is selected: a project owner is only authorized for billing with their project_id.
  const providerSpend = useBillingByProvider(orgId, start_date, end_date, effectiveProjectId);
  const providerOptions = useMemo(
    () => [...new Set((providerSpend.data?.data ?? []).map((p) => p.provider))].sort(),
    [providerSpend.data]
  );

  // Reset appears only when a filter differs from its default, so a narrowed view is always
  // visible as such (§1.1 rule 2/3). Team and Personal own separate filter state.
  const teamFiltersDirty =
    selectedProjectId != null || selectedProvider != null || selectedPeriod.type !== "all_time";
  const personalFiltersDirty = personalProjectId != null || personalPeriod !== "30d";
  const filtersDirty = activeTab === "team" ? teamFiltersDirty : personalFiltersDirty;

  const resetFilters = () => {
    if (activeTab === "team") {
      setSelectedProjectId(undefined);
      setSelectedProvider(undefined);
      setSelectedPeriod(DEFAULT_TEAM_PERIOD);
    } else {
      setPersonalProjectId(undefined);
      setPersonalPeriod("30d");
    }
  };

  return (
    <div className="insights-surface space-y-6">
      <div className="sticky top-0 z-20 -mx-4 space-y-4 border-b border-border bg-background/95 px-4 py-4 backdrop-blur supports-[backdrop-filter]:bg-background/80 md:-mx-6 md:px-6">
        <div className="flex items-center justify-between">
          <div>
            <div className="flex items-center gap-2">
              <h1 className="type-h2">Dashboard</h1>
              {activeTab === "team" && <TrustLegend />}
            </div>
            <p className="text-sm text-muted-foreground">
              Tool usage and cost overview for {currentOrg?.name || "your organization"}
            </p>
          </div>
          <div className="flex items-center gap-3">
            {activeTab === "team" ? (
              <>
                <ProjectFilterDropdown
                  orgId={orgId}
                  value={effectiveProjectId}
                  onChange={setSelectedProjectId}
                  allLabel="All Projects"
                  {...(!isOrgOwner && { projects: ownedProjects, hideAllOption: true })}
                />
                <PeriodSelector value={selectedPeriod} onChange={setSelectedPeriod} />
                <ProviderSelect
                  value={selectedProvider}
                  options={providerOptions}
                  onChange={setSelectedProvider}
                />
              </>
            ) : (
              <>
                <ProjectFilterDropdown
                  orgId={orgId}
                  value={personalProjectId}
                  onChange={setPersonalProjectId}
                />
                <MemberPeriodSelect value={personalPeriod} onChange={setPersonalPeriod} />
              </>
            )}
            {filtersDirty && (
              <Button variant="ghost" size="sm" onClick={resetFilters}>
                Reset
              </Button>
            )}
            {isOrgOwner && (
              <Button asChild variant="outline" size="sm">
                <Link to={AppRoutes.exports}>
                  <Download className="size-4" />
                  Export
                </Link>
              </Button>
            )}
          </div>
        </div>
      </div>

      {/* Team/Personal toggle lives in page content (owner and project-owner only), not pinned. */}
      {canSeeTeamTab && (
        <PillToggle
          value={activeTab}
          options={[
            { label: "Team", value: "team" },
            { label: "Personal", value: "personal" },
          ]}
          onChange={(v) => setSearchParams({ tab: v })}
        />
      )}

      <ConnectDataPrompt orgId={orgId} />

      {activeTab === "personal" ? (
        <MemberDashboard hideHeader period={personalPeriod} projectId={personalProjectId} />
      ) : (
        <InsightsTab
          orgId={orgId}
          summary={summary.data}
          isLoading={summary.isLoading}
          projectId={effectiveProjectId}
          period={selectedPeriod}
          provider={selectedProvider}
        />
      )}

      <SectionNav sections={activeTab === "personal" ? PERSONAL_SECTIONS : TEAM_SECTIONS} />
    </div>
  );
}
