import React, { useMemo, useState } from "react";
import { useParams, Link, useNavigate, useSearchParams } from "react-router-dom";
import { toast } from "sonner";
import {
  AlertCircle,
  Settings,
  MoreHorizontal,
  RefreshCw,
  Trash2,
  Download,
  Loader2,
  Star,
} from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useOrgNavGuard } from "@/hooks/useOrgNavGuard";

import {
  useDeleteProject,
  useProjectStats,
  useProjectDailyByTool,
  useProjectStatsByRepository,
  useProjectRepositories,
  useDisconnectRepo,
  useProjectMembers,
  useCurrentUser,
  useProjectSyncConnectors,
  type ProjectMember,
} from "@/hooks/useApi";
import { exportLimitHint } from "@/lib/exportLimits";
import { useProjectAccess } from "@/hooks/useProjectAccess";

import { useProjectEventsTab } from "@/hooks/useProjectEventsTab";
import { useFavorites } from "@/hooks/useFavorites";
import { formatCost, formatCount, formatTokens } from "@/lib/formatters";
import { bucketGroupLabel } from "@/lib/dashboardUtils";
import { getDashboardTimezone } from "@/lib/display-timezone";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Skeleton } from "@/components/ui/skeleton";
import { Alert, AlertDescription } from "@/components/ui/alert";
import { ProviderLogo } from "@/components/icons";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { EventsTable, EventDrawer, EventFilters } from "@/components/events";
import { GroupedBarChart, type GroupedBarSeries } from "@/components/dashboard";
import { getDaysForRange, type TimeRange, TIME_RANGE_OPTIONS } from "@/lib/chartUtils";
import {
  ProjectReposSection,
  ProjectRepoBreakdown,
  ProjectTeamSection,
  ProjectNotFound,
  ConnectRepoSheet,
  ProjectIssuesTab,
  ProjectConnectorsTab,
  ProjectMembersTab,
  ProjectFeaturesTab,
  ProjectAlertsTab,
} from "@/components/project";
import { TabNav } from "@/components/ui/tab-nav";
import { TabsContent } from "@/components/ui/tabs";
import { formatDistanceToNow, cn, getToolColor, humanizeToolName } from "@/lib/utils";
import { isGitRemoteMissing } from "@/lib/project-git-remote";
import { AppRoutes } from "@/lib/routes";
import { getApiErrorMessage } from "@/lib/api";

function StatCard({
  label,
  subtitle,
  value,
  delta,
  isLoading,
  accent,
  monoValue = true,
}: {
  label: string;
  subtitle?: string;
  value: React.ReactNode;
  delta?: string;
  isLoading?: boolean;
  accent?: React.ReactNode;
  monoValue?: boolean;
}) {
  return (
    <Card className="flex flex-col gap-2 p-4">
      <p className="type-caption font-medium uppercase tracking-wider text-muted-foreground">
        {label}
      </p>
      {isLoading ? (
        <Skeleton className="h-8 w-24" />
      ) : (
        <div className="flex items-center justify-between gap-3">
          <div className="flex flex-col gap-0.5 min-w-0">
            {subtitle && (
              <p className="text-[10px] text-muted-foreground">{subtitle}</p>
            )}
            <p className={cn("type-h3 font-semibold", monoValue && "font-mono-display")}>{value}</p>
            {delta && (
              <p className="type-caption text-muted-foreground">{delta}</p>
            )}
          </div>
          {accent && <div className="shrink-0">{accent}</div>}
        </div>
      )}
    </Card>
  );
}

export function ProjectDetail() {
  const { id } = useParams<{ id: string }>();
  const { currentOrg, currentRole, hasRole } = useOrg();
  const navigate = useNavigate();
  useOrgNavGuard("/projects");
  const [connectRepoOpen, setConnectRepoOpen] = useState(false);
  const [timeRange, setTimeRange] = useState<TimeRange>("7d");

  const selectedDays = getDaysForRange(timeRange);
  const granularity = timeRange === "1y" ? "month" : "day";
  const rangeLabel = TIME_RANGE_OPTIONS.find((o) => o.value === timeRange)?.label ?? "7 days";

  const {
    project,
    isLoading: isLoadingProject,
    isAccessDenied,
  } = useProjectAccess(id || "");
  // A project member who is not owner/viewer (PM) sees no usage on the overview (#83, PRD US 5 / A9).
  // Role comes from the API-resolved project payload; null/undefined fails open (server is the gate).
  // `!!project` keeps the usage queries disabled while loading, so a PM never fires a request.
  const showUsagePanels = !!project && project.currentUserRole !== "member";
  const { data: projectMembers, isLoading: isLoadingMembers } = useProjectMembers(id || "");
  const { data: me } = useCurrentUser();
  const { data: projectStats, isLoading: isLoadingStats } = useProjectStats(id || "", selectedDays, showUsagePanels);
  const { data: dailyByToolData, isLoading: isLoadingDailyByTool, isError: isErrorDailyByTool, refetch: refetchDailyByTool } = useProjectDailyByTool(id || "", selectedDays, granularity, showUsagePanels);
  const { data: projectRepositories, isLoading: isLoadingRepositories } = useProjectRepositories(id || "");
  const { data: repoBreakdown, isLoading: isLoadingRepoBreakdown } = useProjectStatsByRepository(id || "", selectedDays, showUsagePanels);
  const disconnectRepo = useDisconnectRepo(id || "");
  const deleteProject = useDeleteProject();
  const syncConnectors = useProjectSyncConnectors(id || "");
  const { toggleFavorite, favorites } = useFavorites();
  const isFavorited = favorites.some((f) => f.id === id);

  const eventsTab = useProjectEventsTab({
    projectId: id || "",
    orgId: currentOrg?.id || "",
    currentRole,
    ownsOrViewsProject:
      projectMembers?.some(
        (m: ProjectMember) => m.userId === me?.id && (m.role === "owner" || m.role === "viewer")
      ) ?? false,
  });

  const toolChartProps = useMemo(() => {
    if (!dailyByToolData?.data || !dailyByToolData?.tools) return null;

    const tools = dailyByToolData.tools;
    const rawData = dailyByToolData.data;

    const groups: string[] = rawData.map((item) =>
      bucketGroupLabel(item.date, timeRange),
    );

    const data: Record<string, number>[] = rawData.map((item) =>
      Object.fromEntries(tools.map((t) => [t, Number(item[t]) || 0])),
    );

    const series: GroupedBarSeries[] = tools.map((t) => ({
      key: t,
      label: humanizeToolName(t),
      color: getToolColor(t),
    }));

    const totalEvents = data.reduce(
      (sum, d) => sum + tools.reduce((s, t) => s + (d[t] ?? 0), 0),
      0,
    );

    const rangeLabel =
      TIME_RANGE_OPTIONS.find((o) => o.value === timeRange)?.label ?? "7 days";

    return { data, groups, series, totalEvents, rangeLabel };
  }, [dailyByToolData, timeRange]);

  const mostUsedToolEventCount = useMemo(() => {
    if (!dailyByToolData?.data || !dailyByToolData?.tools?.[0]) return null;
    const topTool = dailyByToolData.tools[0];
    return dailyByToolData.data.reduce((sum, row) => sum + (Number(row[topTool]) || 0), 0);
  }, [dailyByToolData]);

  // Permission flags (reused by tab gates)
  const myProjectMembership = projectMembers?.find((m: ProjectMember) => m.userId === me?.id);
  const isProjectOwner = hasRole(["owner"]) || myProjectMembership?.role === "owner";
  const canManageMembers = isProjectOwner;
  // Viewers (viewer in both the org and the project) only observe existing usage — they never
  // send telemetry, so the OTLP setup instructions do not apply to them (AIX-854 QA).
  const isViewerEverywhere =
    currentRole === "viewer" && myProjectMembership?.role === "viewer";
  // Only owners can edit project settings, so the "no git remote" banner (which links there) is
  // hidden for members and viewers (AIX-869).
  const canEditProjectSettings = project?.currentUserRole === "owner";
  // Don't rely on the paginated members list to detect membership — it may not include
  // the current user if the list is large and they appear on a later page. Access itself
  // is gated below by the query's error state (a 403/404 denies access), not by presence
  // of possibly-stale cached project data.
  const isMemberOfProject = !!project;

  const [searchParams, setSearchParams] = useSearchParams();
  const tabParam = searchParams.get("tab");
  const activeTab = useMemo(() => {
    const allowed = new Set(["overview", "events", "issues"]);
    if (isMemberOfProject) {
      allowed.add("members");
      allowed.add("integrations");
      allowed.add("features");
    }
    if (isProjectOwner) {
      allowed.add("alerts");
    }
    if (tabParam && allowed.has(tabParam)) return tabParam;
    return "overview";
  }, [tabParam, isMemberOfProject, isProjectOwner]);

  const handleSyncConnectors = async () => {
    try {
      const response = await syncConnectors.mutateAsync();
      if (response.data.length === 0) {
        toast.info("No active connectors to sync");
      } else {
        toast.success("Connector sync started");
      }
    } catch (error) {
      toast.error(getApiErrorMessage(error, "Failed to sync connectors. Please try again."));
    }
  };

  const handleDelete = async () => {
    if (!id) return;
    if (window.confirm("Are you sure you want to delete this project?")) {
      try {
        await deleteProject.mutateAsync(id);
        navigate(AppRoutes.projects.root);
      } catch (error) {
        toast.error(getApiErrorMessage(error, "Failed to delete project. Please try again."));
      }
    }
  };

  if (isLoadingProject) {
    return (
      <div className="space-y-6">
        <div className="flex items-center gap-4">
          <Skeleton className="size-9" />
          <div className="space-y-2">
            <Skeleton className="h-7 w-48" />
            <Skeleton className="h-4 w-64" />
          </div>
        </div>
        <div className="grid gap-4 grid-cols-2 md:grid-cols-4">
          {Array.from({ length: 4 }).map((_, i) => (
            <Skeleton key={i} className="h-24" />
          ))}
        </div>
        <Skeleton className="h-[400px]" />
      </div>
    );
  }

  if (isAccessDenied || !project) {
    return <ProjectNotFound />;
  }

  const hasAttributedEventCount = Object.prototype.hasOwnProperty.call(project, "eventCount");
  const hasAttributedCostUsd = Object.prototype.hasOwnProperty.call(project, "totalCostUsd");

  const attributedEventCount = project.eventCount;
  const attributedCostUsd = project.totalCostUsd;

  return (
    <div className="space-y-6">
      {/* Breadcrumb */}
      <div className="flex items-center gap-1.5 type-caption text-muted-foreground">
        <Link to={AppRoutes.projects.root} className="hover:text-foreground transition-colors">
          Projects
        </Link>
        <span>/</span>
        <span className="text-foreground">{project.name}</span>
      </div>

      <div className="relative">
        <h1 className="type-h2">{project.name}</h1>
        {project.description && (
          <p className="mt-2 type-caption text-muted-foreground max-w-xl">{project.description}</p>
        )}
        <div className="absolute right-0 top-0 flex items-center gap-1">
          <Button
            variant="ghost"
            size="icon"
            className={cn("size-7 transition-colors", isFavorited ? "text-warning" : "text-muted-foreground hover:text-warning")}
            aria-label={isFavorited ? "Remove from favorites" : "Add to favorites"}
            onClick={() => id && toggleFavorite({ id, name: project.name, organization: currentOrg ? { id: currentOrg.id, name: currentOrg.name } : undefined })}
          >
            <Star className={cn("size-4", isFavorited && "fill-current")} />
          </Button>
          {isProjectOwner && (
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="ghost" size="icon" className="size-7" aria-label="Project actions">
                  <MoreHorizontal className="size-4" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                <DropdownMenuItem onClick={() => navigate(AppRoutes.projects.settings(id || ""))}>
                  <Settings className="mr-2 size-4" />
                  Settings
                </DropdownMenuItem>
                <DropdownMenuItem
                  onSelect={(e) => e.preventDefault()}
                  onClick={handleSyncConnectors}
                  disabled={syncConnectors.isPending}
                >
                  <RefreshCw className={cn("mr-2 size-4", syncConnectors.isPending && "animate-spin")} />
                  Sync connectors
                </DropdownMenuItem>
                <DropdownMenuSeparator />
                <DropdownMenuItem className="text-destructive" onClick={handleDelete}>
                  <Trash2 className="mr-2 size-4" />
                  Delete project
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          )}
        </div>
      </div>

      {canEditProjectSettings && isGitRemoteMissing(project) && (
        <Alert
          className="border-warning/30 bg-warning/10 text-warning-foreground dark:border-warning/25 dark:bg-warning/10 dark:text-warning-foreground [&>svg]:text-warning dark:[&>svg]:text-warning"
        >
          <AlertCircle className="size-4 shrink-0" />
          <AlertDescription className="text-warning-foreground dark:text-warning/80">
            <p className="font-medium text-warning-foreground dark:text-warning/70">
              No git remote configured for CLI attribution
            </p>
            <p className="mt-1 text-sm text-warning-foreground/90 dark:text-warning/80">
              Events from the Aixle Insights CLI will not be automatically matched to this project until you set the
              repository&apos;s{" "}
              <code className="rounded bg-warning/15 px-1 py-0.5 font-mono text-xs">git remote get-url origin</code>{" "}
              value in project settings.
            </p>
            <Button asChild variant="link" className="mt-2 h-auto p-0 text-warning-foreground underline dark:text-warning/70">
              <Link to={AppRoutes.projects.settings(id || "")}>Open project settings</Link>
            </Button>
          </AlertDescription>
        </Alert>
      )}

      <TabNav
        tabs={[
          { label: "Overview", key: "overview" },
          { label: "Events", key: "events" },
          ...(isMemberOfProject ? [{ label: "Members", key: "members" }] : []),
          ...(isMemberOfProject ? [{ label: "Integrations", key: "integrations" }] : []),
          ...(isMemberOfProject ? [{ label: "Features", key: "features" }] : []),
          ...(isProjectOwner ? [{ label: "Alerts", key: "alerts" }] : []),
          { label: "Issues", key: "issues" },
        ]}
        activeTab={activeTab}
        onChange={(value) => setSearchParams({ tab: value }, { replace: true })}
      >

        {/* ── Overview ── */}
        <TabsContent value="overview" className="space-y-6 mt-4">
          {showUsagePanels && (
            <>
          {/* Stat cards */}
          <div className="grid gap-4 grid-cols-2 md:grid-cols-4">
            <StatCard
              label="Total Events"
              subtitle="All-time attributed"
              value={hasAttributedEventCount ? formatCount(attributedEventCount ?? 0) : "—"}
              isLoading={isLoadingStats}
              delta={projectStats ? `${formatCount(projectStats.totalEvents)} last ${rangeLabel}` : undefined}
            />
            <StatCard
              label="Total Cost"
              subtitle="All-time attributed"
              value={hasAttributedCostUsd ? formatCost(attributedCostUsd ?? 0) : "—"}
              isLoading={isLoadingStats}
              delta={projectStats ? `${formatCost(projectStats.totalCost)} last ${rangeLabel}` : undefined}
            />
            <StatCard
              label="Total Tokens"
              subtitle={`Last ${rangeLabel}`}
              value={projectStats ? formatTokens(projectStats.totalTokensIn + projectStats.totalTokensOut) : "—"}
              isLoading={isLoadingStats}
              delta={projectStats ? `${formatTokens(projectStats.totalTokensIn)} in · ${formatTokens(projectStats.totalTokensOut)} out` : undefined}
            />
            <StatCard
              label="Most Used Tool"
              subtitle={`Last ${rangeLabel}`}
              value={dailyByToolData?.tools[0] ? humanizeToolName(dailyByToolData.tools[0]) : "—"}
              isLoading={isLoadingDailyByTool}
              delta={mostUsedToolEventCount !== null ? `${formatCount(mostUsedToolEventCount)} events` : undefined}
              accent={dailyByToolData?.tools[0] ? <ProviderLogo provider={dailyByToolData.tools[0]} size="lg" showBackground /> : undefined}
              monoValue={false}
            />
          </div>

          {(toolChartProps || isLoadingDailyByTool) && (
            <GroupedBarChart
              data={toolChartProps?.data ?? []}
              groups={toolChartProps?.groups ?? []}
              series={toolChartProps?.series ?? []}
              yLabel="Events"
              title="Usage by Tool"
              description={
                toolChartProps
                  ? `${formatCount(toolChartProps.totalEvents)} events in the last ${toolChartProps.rangeLabel}`
                  : undefined
              }
              headerAction={
                <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
                  <span className="type-caption break-all text-muted-foreground">
                    Timezone: {getDashboardTimezone()}
                  </span>
                  <Select
                    value={timeRange}
                    onValueChange={(v) => setTimeRange(v as TimeRange)}
                  >
                    <SelectTrigger className="h-8 w-[100px] text-xs">
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {TIME_RANGE_OPTIONS.map((opt) => (
                        <SelectItem key={opt.value} value={opt.value} className="text-xs">
                          {opt.label}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
              }
              isLoading={isLoadingDailyByTool}
              isError={isErrorDailyByTool}
              onRetry={() => refetchDailyByTool()}
            />
          )}

            </>
          )}

          {/* Repositories + Leaderboard */}
          <div className="grid gap-4 md:grid-cols-2">
            <ProjectReposSection
              repositories={projectRepositories}
              isLoading={isLoadingRepositories}
              onConnectRepo={isProjectOwner ? () => setConnectRepoOpen(true) : undefined}
              onDisconnect={
                isProjectOwner
                  ? async (repoId) => {
                      try {
                        return await disconnectRepo.mutateAsync(repoId);
                      } catch (error) {
                        toast.error(
                          getApiErrorMessage(
                            error,
                            "Could not remove this repository. Unlink it from its other projects first.",
                          ),
                        );
                        throw error;
                      }
                    }
                  : undefined
              }
            />

            {isProjectOwner && (
              <ProjectTeamSection
                members={projectMembers}
                isLoading={isLoadingMembers}
                projectId={id}
                orgId={currentOrg?.id}
              />
            )}
          </div>

          {showUsagePanels && (
            <ProjectRepoBreakdown stats={repoBreakdown?.data} totals={repoBreakdown?.meta?.totals} isLoading={isLoadingRepoBreakdown} />
          )}

          {showUsagePanels && (project.sourceControlSummary?.length ?? 0) > 0 && (
            <Card>
              <CardHeader>
                <CardTitle className="type-body-lg">Source Control Activity</CardTitle>
                <CardDescription>
                  Recent synced repository activity across linked providers
                </CardDescription>
              </CardHeader>
              <CardContent className="grid gap-3 md:grid-cols-2">
                {project.sourceControlSummary?.map((summary) => (
                  <div key={summary.provider} className="rounded-lg border p-4">
                    <div className="flex items-center gap-3">
                      <ProviderLogo provider={summary.provider} size="sm" showBackground />
                      <div>
                        <p className="text-sm font-medium capitalize">{summary.provider}</p>
                        <p className="type-caption text-muted-foreground">
                          {summary.repositoryCount} repos
                          {(summary.linkedRepositoryCount ?? 0) > 0 &&
                            ` · ${summary.linkedRepositoryCount} linked`}
                        </p>
                      </div>
                    </div>
                    <div className="mt-3 grid grid-cols-3 gap-2 text-sm">
                      <div>
                        <p className="text-muted-foreground">Commits</p>
                        <p className="font-medium">{summary.commitCount}</p>
                      </div>
                      <div>
                        <p className="text-muted-foreground">Reviews</p>
                        <p className="font-medium">{summary.reviewCount}</p>
                      </div>
                      <div>
                        <p className="text-muted-foreground">Pipelines</p>
                        <p className="font-medium">{summary.pipelineCount}</p>
                      </div>
                    </div>
                    {(summary.lastActivityAt || summary.lastSyncAt) && (
                      <p className="mt-3 text-xs text-muted-foreground">
                        {summary.lastActivityAt ? `Latest activity ${formatDistanceToNow(summary.lastActivityAt)}` : null}
                        {summary.lastActivityAt && summary.lastSyncAt ? " · " : ""}
                        {summary.lastSyncAt ? `Synced ${formatDistanceToNow(summary.lastSyncAt)}` : null}
                      </p>
                    )}
                  </div>
                ))}
              </CardContent>
            </Card>
          )}

          {(project.issueThroughputSummary?.length ?? 0) > 0 && (
            <Card>
              <CardHeader>
                <CardTitle className="type-body-lg">Issue Throughput</CardTitle>
                <CardDescription>
                  Recent synced issue lifecycle activity for project members
                </CardDescription>
              </CardHeader>
              <CardContent className="grid gap-3 md:grid-cols-2">
                {project.issueThroughputSummary?.map((summary) => (
                  <div key={summary.provider} className="rounded-lg border p-4">
                    <div className="flex items-center gap-3">
                      <ProviderLogo provider={summary.provider} size="sm" showBackground />
                      <div>
                        <p className="text-sm font-medium capitalize">{summary.provider}</p>
                        <p className="type-caption text-muted-foreground">
                          Synced issue throughput
                        </p>
                      </div>
                    </div>
                    <div className="mt-3 grid grid-cols-4 gap-2 text-sm">
                      <div>
                        <p className="text-muted-foreground">Issues</p>
                        <p className="font-medium">{summary.issueCount}</p>
                      </div>
                      <div>
                        <p className="text-muted-foreground">Completed</p>
                        <p className="font-medium">{summary.completedCount}</p>
                      </div>
                      <div>
                        <p className="text-muted-foreground">State Changes</p>
                        <p className="font-medium">{summary.stateChangeCount}</p>
                      </div>
                      <div>
                        <p className="text-muted-foreground">Cycles</p>
                        <p className="font-medium">{summary.cycleCount}</p>
                      </div>
                    </div>
                    {(summary.lastActivityAt || summary.lastSyncAt) && (
                      <p className="mt-3 text-xs text-muted-foreground">
                        {summary.lastActivityAt ? `Latest activity ${formatDistanceToNow(summary.lastActivityAt)}` : null}
                        {summary.lastActivityAt && summary.lastSyncAt ? " · " : ""}
                        {summary.lastSyncAt ? `Synced ${formatDistanceToNow(summary.lastSyncAt)}` : null}
                      </p>
                    )}
                  </div>
                ))}
              </CardContent>
            </Card>
          )}

          <ConnectRepoSheet
            projectId={id || ""}
            open={connectRepoOpen}
            onOpenChange={setConnectRepoOpen}
            onSuccess={() => setConnectRepoOpen(false)}
          />
        </TabsContent>

        {/* ── Events ── */}
        <TabsContent value="events" className="space-y-4 mt-4">
          <EventFilters
            filters={eventsTab.filters}
            repositories={eventsTab.repositories}
            onFiltersChange={eventsTab.handleFiltersChange}
            tools={eventsTab.toolFilterOptions}
            trailing={
              isProjectOwner ? (
                <Button
                  variant="outline"
                  size="sm"
                  onClick={eventsTab.handleExport}
                  disabled={eventsTab.isExporting || eventsTab.exportQueued}
                  title={exportLimitHint(eventsTab.exportMaxRows)}
                >
                  {eventsTab.isExporting || eventsTab.exportQueued ? (
                    <Loader2 className="mr-2 size-4 animate-spin" />
                  ) : (
                    <Download className="mr-2 size-4" />
                  )}
                  <span className="hidden sm:inline">{eventsTab.exportQueued ? "Preparing…" : eventsTab.isExporting ? "Exporting…" : "Export"}</span>
                </Button>
              ) : undefined
            }
            hint={
              isProjectOwner ? (
                <p data-testid="export-limit-hint" className="type-caption max-w-sm text-muted-foreground">
                  {exportLimitHint(eventsTab.exportMaxRows)}
                </p>
              ) : undefined
            }
          />

          <EventsTable
            events={eventsTab.filteredAndSortedEvents}
            isLoading={eventsTab.isLoading}
            sortField={eventsTab.sort}
            sortDirection={eventsTab.sortDir}
            onSort={eventsTab.handleSort}
            onEventClick={(eid) => {
              eventsTab.setSelectedId(eid);
              eventsTab.setDrawerOpen(true);
            }}
            selectedEventId={eventsTab.selectedId}
            showUserColumn={eventsTab.showUserCol}
            showRepositoryColumn={(projectRepositories?.length ?? 0) > 1}
          />

          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between text-sm text-muted-foreground">
            <div className="flex items-center gap-2">
              <p>
                {`Showing ${eventsTab.filteredAndSortedEvents.length} of ${eventsTab.totalCount} events`}
              </p>
              <Select
                value={String(eventsTab.pageSize)}
                onValueChange={(v) => eventsTab.setPageSize(Number(v))}
              >
                <SelectTrigger className="h-8 w-auto">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {[10, 25, 50, 100].map((n) => (
                    <SelectItem key={n} value={String(n)}>{n} / page</SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            {eventsTab.totalPages > 1 && (
              <div className="flex items-center gap-2">
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => eventsTab.setPage((p) => Math.max(1, p - 1))}
                  disabled={eventsTab.page === 1}
                >
                  Previous
                </Button>
                <span className="text-xs sm:text-sm">Page {eventsTab.page} of {eventsTab.totalPages}</span>
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => eventsTab.setPage((p) => Math.min(eventsTab.totalPages, p + 1))}
                  disabled={eventsTab.page >= eventsTab.totalPages}
                >
                  Next
                </Button>
              </div>
            )}
          </div>

          <EventDrawer
            eventId={eventsTab.selectedId}
            open={eventsTab.drawerOpen}
            onOpenChange={eventsTab.setDrawerOpen}
            onNavigate={eventsTab.handleNavigate}
            hasPrev={eventsTab.selectedIndex > 0}
            hasNext={eventsTab.selectedIndex < eventsTab.filteredAndSortedEvents.length - 1}
            projectId={id || ""}
          />
        </TabsContent>

        {/* ── Members ── */}
        {isMemberOfProject && (
          <TabsContent value="members" className="mt-4">
            <ProjectMembersTab
              projectId={id || ""}
              orgId={currentOrg?.id || ""}
              isProjectOwner={isProjectOwner}
              canManageMembers={canManageMembers}
            />
          </TabsContent>
        )}

        {/* ── Integrations ── */}
        {isMemberOfProject && (
          <TabsContent value="integrations" className="mt-4">
            <ProjectConnectorsTab projectId={id || ""} orgId={currentOrg?.id || ""} readOnly={!isProjectOwner} hideOtelSetup={isViewerEverywhere} />
          </TabsContent>
        )}

        {/* ── Features ── */}
        {isMemberOfProject && (
          <TabsContent value="features" className="mt-4">
            <ProjectFeaturesTab projectId={id || ""} orgId={currentOrg?.id || ""} />
          </TabsContent>
        )}

        {/* ── Issues ── */}
        <TabsContent value="issues" className="mt-4">
          <ProjectIssuesTab projectId={id || ""} project={project} />
        </TabsContent>

        {/* ── Alerts (owner-only) ── */}
        {isProjectOwner && (
          <TabsContent value="alerts" className="mt-4">
            <ProjectAlertsTab projectId={id || ""} />
          </TabsContent>
        )}
      </TabNav>
    </div>
  );
}
