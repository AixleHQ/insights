import { useState, useMemo, useCallback } from "react";
import { useSearchParams } from "react-router-dom";
export type EventsNavState = { eventIds: string[]; currentIndex: number };
import { CheckSquare, Download, Loader2, RefreshCw } from "lucide-react";
import { useQueryClient } from "@tanstack/react-query";
import { useOrg } from "@/contexts/OrgContext";
import { toast } from "sonner";
import { EXPORT_FAILED_MESSAGE, useProjectRepositories, useEvents, useExportEvents, useProjects, useCurrentUser, useEventsSummary, useOrganizationMembers, queryKeys } from "@/hooks/useApi";
import { getApiErrorMessage } from "@/lib/api";
import { exportLimitHint } from "@/lib/exportLimits";
import { useDebouncedValue } from "@/hooks/useDebouncedValue";
import { useEventsPageUpdates } from "@/hooks/useWebSocket";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  EventFilters,
  EventsTable,
  EventDrawer,
  type EventFiltersState,
  type EventRow,
} from "@/components/events";
import { resolveRepositoryId } from "@/lib/eventRepositoryFilter";
import type { EventsToolFilterOption } from "@/lib/eventsToolFilters";
import { formatLocalDate, humanizeToolName, toEventRow } from "@/lib/utils";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { showEventsUserColumn, type SortField, type SortDirection } from "@/lib/eventAccess";
import { UnattributedEvents } from "./UnattributedEvents";
import { AttributionRunControl } from "@/components/events/AttributionRunControl";
import type { EventSortBy } from "@/hooks/useApi";

// tokens_in is intentionally absent: the table shows a combined in+out token
// count, so sorting by tokens_in alone would not match what the user sees.
const SORT_FIELD_API_MAP: Record<SortField, EventSortBy> = {
  created_at: "occurred_at",
  tool_name: "tool_name",
  risk_level: "risk_level",
  cost_usd: "cost_usd",
};

const clientTimezone =
  typeof Intl !== "undefined"
    ? Intl.DateTimeFormat().resolvedOptions().timeZone
    : "UTC";

type EventsTab = "all" | "not_assigned";

export function Events() {
  const { currentOrg, hasRole, currentRole } = useOrg();
  const { data: me, isLoading: isLoadingMe } = useCurrentUser();
  const isOwnerOrPlatformAdmin =
    hasRole(["owner"]) || (!isLoadingMe && Boolean(me?.globalAdmin ?? me?.super_admin));
  const showNotAssignedTab = Boolean(currentOrg) && isOwnerOrPlatformAdmin;
  const [activeTab, setActiveTab] = useState<EventsTab>("all");
  const [bulkAssign, setBulkAssign] = useState<{ fn: () => void; count: number } | null>(null);
  const [assignEventFn, setAssignEventFn] = useState<((eventId: string) => void) | null>(null);

  const handleBulkAssignChange = useCallback(
    (fn: (() => void) | null, count: number) => {
      setBulkAssign(fn ? { fn, count } : null);
    },
    []
  );

  const handleAssignReady = useCallback((fn: (eventId: string) => void) => {
    setAssignEventFn(() => fn);
  }, []);
  const queryClient = useQueryClient();
  const [urlParams] = useSearchParams();
  const [filters, setFilters] = useState<EventFiltersState>(() => ({
    tools: urlParams.get("tool_name") ? [urlParams.get("tool_name")!] : undefined,
    riskLevels: urlParams.get("risk_level")
      ? [urlParams.get("risk_level")!]
      : undefined,
    userId: urlParams.get("user_id") || undefined,
    userName: urlParams.get("user_name") || undefined,
    projectIds: urlParams.get("project_id") ? [urlParams.get("project_id")!] : undefined,
    dateFrom: urlParams.get("date_from") || undefined,
    dateTo: urlParams.get("date_to") || undefined,
  }));
  const [sortField, setSortField] = useState<SortField>("created_at");
  const [sortDirection, setSortDirection] = useState<SortDirection>("desc");
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState(25);
  const [selectedEventId, setSelectedEventId] = useState<string | null>(null);
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [exportQueued, setExportQueued] = useState(false);

  const { data: orgProjects } = useProjects(currentOrg?.id || "");
  const ownsAnyProject = (orgProjects ?? []).some((p) => p.currentUserRole === "owner");
  const { data: orgMembers } = useOrganizationMembers(currentOrg?.id || "", {
    enabled: isOwnerOrPlatformAdmin && !!currentOrg?.id,
  });
  const { data: eventsSummary } = useEventsSummary(currentOrg?.id || "");

  const toolFilterOptions = useMemo<EventsToolFilterOption[]>(() => {
    const byTool = eventsSummary?.byTool;
    if (!byTool || Object.keys(byTool).length === 0) return [];
    return Object.keys(byTool)
      .sort()
      .map((slug) => ({ value: slug, label: humanizeToolName(slug) }));
  }, [eventsSummary]);

  const debouncedSearch = useDebouncedValue(filters.search ?? "", 350);

  // The User filter is admin/owner-only. Strip userId/userName reactively so a
  // hand-crafted ?user_id= deep-link can't surface the filter (chip or API param)
  // for a plain member. Derived, not init-only: isOwnerOrPlatformAdmin flips
  // false→true once useCurrentUser resolves for a non-owner platform admin.
  const effectiveFilters = useMemo<EventFiltersState>(
    () =>
      isOwnerOrPlatformAdmin
        ? filters
        : { ...filters, userId: undefined, userName: undefined },
    [filters, isOwnerOrPlatformAdmin],
  );

  // Repository needs exactly one real project in scope that has 2+ repositories.
  const scopeProjectId =
    filters.projectIds?.length === 1 && filters.projectIds[0] !== "none" ? filters.projectIds[0] : "";
  const { data: scopeRepos } = useProjectRepositories(scopeProjectId);
  const repositoriesForFilter =
    scopeProjectId && scopeRepos && scopeRepos.length >= 2 ? scopeRepos : undefined;
  const effectiveRepositoryId = resolveRepositoryId(repositoriesForFilter, filters.repositoryId);

  const apiParams = useMemo(() => ({
    page,
    per_page: pageSize,
    tool_name: filters.tools,
    risk_level: filters.riskLevels,
    event_type: filters.eventTypes,
    project_id: filters.projectIds,
    repository_id: effectiveRepositoryId,
    user_id: effectiveFilters.userId,
    start_date: filters.dateFrom,
    end_date: filters.dateTo,
    sort_by: SORT_FIELD_API_MAP[sortField],
    direction: sortDirection,
    tz: clientTimezone,
    search: debouncedSearch || undefined,
  }), [page, pageSize, filters.tools, filters.riskLevels, filters.eventTypes, filters.projectIds, effectiveRepositoryId, effectiveFilters.userId, filters.dateFrom, filters.dateTo, sortField, sortDirection, debouncedSearch]);

  const { data: eventsResponse, isLoading, isFetching, isError, refetch } = useEvents(
    currentOrg?.id || "",
    apiParams
  );

  const { exportEvents, isExporting } = useExportEvents(currentOrg?.id || "", {
    onQueued: () => setExportQueued(true),
    onError: () => toast.error(EXPORT_FAILED_MESSAGE),
    onSettled: () => setExportQueued(false),
  });

  const invalidateOrgEvents = useCallback(() => {
    if (!currentOrg?.id) return;
    void queryClient.invalidateQueries({
      queryKey: ["organizations", currentOrg.id, "events"],
    });
  }, [queryClient, currentOrg]);

  useEventsPageUpdates({
    onNewEvent: invalidateOrgEvents,
    onEventUpdated: invalidateOrgEvents,
  });

  const events: EventRow[] = useMemo(
    () => eventsResponse?.data?.map(toEventRow) || [],
    [eventsResponse]
  );

  const handleSort = (field: SortField) => {
    if (sortField === field) {
      setSortDirection((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setSortField(field);
      setSortDirection("desc");
    }
    setPage(1);
  };

  const handleExport = async () => {
    setExportQueued(false);
    const startStr = filters.dateFrom ?? "all";
    const endStr = filters.dateTo ?? formatLocalDate(new Date());
    const filename = `aixle-insights-events-${startStr}-${endStr}.csv`;

    try {
      await exportEvents({
        tool_name: filters.tools,
        risk_level: filters.riskLevels,
        event_type: filters.eventTypes,
        start_date: filters.dateFrom,
        end_date: filters.dateTo,
        project_id: filters.projectIds,
        repository_id: effectiveRepositoryId,
        user_id: effectiveFilters.userId,
        sort_by: SORT_FIELD_API_MAP[sortField],
        direction: sortDirection,
        tz: clientTimezone,
        search: filters.search || undefined,
        filename,
      }, { onQueued: () => setExportQueued(true) });
    } catch (err) {
      console.error("Export failed:", err);
      toast.error(getApiErrorMessage(err, EXPORT_FAILED_MESSAGE));
    } finally {
      setExportQueued(false);
    }
  };

  const handleRefresh = () => {
    queryClient.invalidateQueries({ queryKey: queryKeys.events.all(currentOrg?.id || "", apiParams) });
  };

  const handleEventClick = useCallback((eventId: string) => {
    setSelectedEventId(eventId);
    setDrawerOpen(true);
  }, []);

  const handleNavigate = useCallback((direction: "prev" | "next") => {
    if (!selectedEventId) return;
    const currentIndex = events.findIndex((e) => e.id === selectedEventId);
    if (currentIndex === -1) return;

    const newIndex = direction === "prev" ? currentIndex - 1 : currentIndex + 1;
    if (newIndex >= 0 && newIndex < events.length) {
      setSelectedEventId(events[newIndex].id);
    }
  }, [selectedEventId, events]);

  const selectedEventIndex = selectedEventId
    ? events.findIndex((e) => e.id === selectedEventId)
    : -1;

  const totalPages = eventsResponse?.meta?.total_pages || 1;
  const totalCount = eventsResponse?.meta?.total_count || 0;

  const handleTabChange = useCallback((value: string) => {
    const nextTab = value as EventsTab;
    setActiveTab(nextTab);
    setPage(1);

    if (nextTab === "not_assigned") {
      setFilters((prev) => ({
        ...prev,
        riskLevels: undefined,
        eventTypes: undefined,
        projectIds: undefined,
        repositoryId: undefined,
        userId: undefined,
        userName: undefined,
      }));
      return;
    }

    setBulkAssign(null);
    setFilters((prev) => ({ ...prev, minConfidence: undefined }));
  }, []);

  return (
    <div className="space-y-6">
      <div>
        <h1 className="type-h2">Events</h1>
      </div>

      {showNotAssignedTab && (
        <div className="flex flex-wrap items-start justify-between gap-4">
          <Tabs value={activeTab} onValueChange={handleTabChange}>
            <TabsList variant="line">
              <TabsTrigger value="all">All</TabsTrigger>
              <TabsTrigger value="not_assigned">Not Assigned</TabsTrigger>
            </TabsList>
          </Tabs>
          {activeTab === "not_assigned" && currentOrg?.id && (
            <AttributionRunControl orgId={currentOrg.id} />
          )}
        </div>
      )}

      <EventFilters
        filters={{ ...effectiveFilters, repositoryId: effectiveRepositoryId }}
        repositories={repositoriesForFilter}
        onFiltersChange={(newFilters) => {
          setFilters(newFilters);
          setPage(1);
        }}
        tools={toolFilterOptions}
        projects={orgProjects}
        members={isOwnerOrPlatformAdmin ? orgMembers : undefined}
        showConfidence={activeTab === "not_assigned"}
        hideAdvancedFilters={activeTab === "not_assigned"}
        trailing={
          <div className="flex items-center gap-2">
            {activeTab === "not_assigned" && bulkAssign && (
              <Button size="sm" onClick={bulkAssign.fn}>
                <CheckSquare className="mr-2 size-4" />
                Assign {bulkAssign.count} selected
              </Button>
            )}
            <Button
              variant="outline"
              size="icon-sm"
              onClick={handleRefresh}
              disabled={isFetching}
              aria-label="Refresh"
            >
              <RefreshCw className={`size-3.5 ${isFetching ? "animate-spin" : ""}`} />
            </Button>
            {isOwnerOrPlatformAdmin && (
              <Button variant="outline" size="sm" onClick={handleExport} disabled={isExporting || exportQueued} title={exportLimitHint(eventsSummary?.exportMaxRows)}>
                {isExporting || exportQueued ? (
                  <Loader2 className="mr-2 size-4 animate-spin" />
                ) : (
                  <Download className="mr-2 size-4" />
                )}
                {exportQueued ? "Preparing…" : isExporting ? "Exporting…" : "Export"}
              </Button>
            )}
          </div>
        }
        hint={
          isOwnerOrPlatformAdmin ? (
            <p data-testid="export-limit-hint" className="type-caption max-w-sm text-muted-foreground">
              {exportLimitHint(eventsSummary?.exportMaxRows)}
            </p>
          ) : undefined
        }
      />

      {activeTab === "not_assigned" && (
        <UnattributedEvents
          embedded
          toolFilter={filters.tools?.[0]}
          startDate={filters.dateFrom}
          endDate={filters.dateTo}
          minConfidence={filters.minConfidence}
          search={filters.search}
          onBulkAssignChange={handleBulkAssignChange}
          onEventClick={handleEventClick}
          onAssignReady={handleAssignReady}
        />
      )}

      <EventDrawer
        eventId={selectedEventId}
        open={drawerOpen}
        onOpenChange={setDrawerOpen}
        onNavigate={activeTab === "all" ? handleNavigate : undefined}
        hasPrev={activeTab === "all" && selectedEventIndex > 0}
        hasNext={activeTab === "all" && selectedEventIndex < events.length - 1}
        onAssign={activeTab === "not_assigned" && assignEventFn ? assignEventFn : undefined}
        eventIds={activeTab === "all" ? events.map((e) => e.id) : undefined}
        eventIndex={activeTab === "all" ? selectedEventIndex : undefined}
      />

      {activeTab === "all" && (
        <>
          <EventsTable
            events={events}
            isLoading={isLoading}
            isError={isError}
            onRetry={() => refetch()}
            sortField={sortField}
            sortDirection={sortDirection}
            onSort={handleSort}
            onEventClick={handleEventClick}
            selectedEventId={selectedEventId}
            showUserColumn={showEventsUserColumn(currentRole, ownsAnyProject) || (!isLoadingMe && Boolean(me?.globalAdmin ?? me?.super_admin))}
          />

          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between text-sm text-muted-foreground">
            <div className="flex items-center gap-2">
              <p>
                {`Showing ${events.length} of ${totalCount} events`}
              </p>
              <Select
                value={String(pageSize)}
                onValueChange={(v) => {
                  setPageSize(Number(v));
                  setPage(1);
                }}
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
            {totalPages > 1 && (
              <div className="flex items-center justify-between sm:justify-end gap-2">
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => setPage((p) => Math.max(1, p - 1))}
                  disabled={page === 1}
                >
                  Previous
                </Button>
                <span className="text-xs sm:text-sm">
                  Page {page} of {totalPages}
                </span>
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => setPage((p) => Math.min(totalPages, p + 1))}
                  disabled={page === totalPages}
                >
                  Next
                </Button>
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
}
