import { useState, useMemo, useCallback } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import {
  useEvents,
  useEventsSummary,
  useExportEvents,
  EXPORT_FAILED_MESSAGE,
  useCurrentUser,
  useProjectRepositories,
  type ProjectRepository,
} from "@/hooks/useApi";
import { getApiErrorMessage } from "@/lib/api";
import { useDebouncedValue } from "@/hooks/useDebouncedValue";
import { useEventsPageUpdates } from "@/hooks/useWebSocket";
import { showEventsUserColumn, type SortField, type SortDirection, riskLevelOrder } from "@/lib/eventAccess";
import { humanizeToolName, toEventRow } from "@/lib/utils";
import type { EventFiltersState, EventRow } from "@/components/events";
import { resolveRepositoryId } from "@/lib/eventRepositoryFilter";
import type { EventsToolFilterOption } from "@/lib/eventsToolFilters";
import { getDashboardTimezone } from "@/lib/display-timezone";

export interface ProjectEventsTab {
  /** Server-side export row cap (EXPORT_MAX_ROWS); undefined until the summary loads. */
  exportMaxRows?: number;
  filters: EventFiltersState;
  /** Project repositories when the project has 2+, else undefined (filter hidden). */
  repositories: ProjectRepository[] | undefined;
  sort: SortField;
  sortDir: SortDirection;
  page: number;
  setPage: React.Dispatch<React.SetStateAction<number>>;
  pageSize: number;
  setPageSize: (size: number) => void;
  selectedId: string | null;
  setSelectedId: React.Dispatch<React.SetStateAction<string | null>>;
  drawerOpen: boolean;
  setDrawerOpen: React.Dispatch<React.SetStateAction<boolean>>;
  exportQueued: boolean;
  isLoading: boolean;
  isExporting: boolean;
  filteredAndSortedEvents: EventRow[];
  toolFilterOptions: EventsToolFilterOption[];
  totalPages: number;
  totalCount: number;
  selectedIndex: number;
  showUserCol: boolean;
  handleFiltersChange: (f: EventFiltersState) => void;
  handleSort: (field: SortField) => void;
  handleNavigate: (direction: "prev" | "next") => void;
  handleExport: () => Promise<void>;
}

export function useProjectEventsTab({
  projectId,
  orgId,
  currentRole,
  ownsOrViewsProject = false,
}: {
  projectId: string;
  orgId: string;
  currentRole: string | null;
  ownsOrViewsProject?: boolean;
}): ProjectEventsTab {
  const queryClient = useQueryClient();
  const { data: me } = useCurrentUser();

  const [filters, setFilters] = useState<EventFiltersState>({});
  const [page, setPage] = useState(1);
  const [pageSize, setPageSizeState] = useState(25);

  const setPageSize = useCallback((size: number) => {
    setPageSizeState(size);
    setPage(1);
  }, []);
  const [sort, setSort] = useState<SortField>("created_at");
  const [sortDir, setSortDir] = useState<SortDirection>("desc");
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [exportQueued, setExportQueued] = useState(false);

  const { data: projectRepos } = useProjectRepositories(projectId);
  const repositories = projectRepos && projectRepos.length >= 2 ? projectRepos : undefined;
  const effectiveRepositoryId = resolveRepositoryId(repositories, filters.repositoryId);

  const debouncedSearch = useDebouncedValue(filters.search ?? "", 350);

  const dashboardTz = getDashboardTimezone();

  const eventsParams = useMemo(
    () => ({
      page,
      per_page: pageSize,
      project_id: projectId,
      repository_id: effectiveRepositoryId,
      tool_name: filters.tools,
      risk_level: filters.riskLevels,
      event_type: filters.eventTypes,
      start_date: filters.dateFrom,
      end_date: filters.dateTo,
      tz: dashboardTz,
      search: debouncedSearch || undefined,
    }),
    [projectId, effectiveRepositoryId, page, pageSize, filters.tools, filters.riskLevels, filters.eventTypes, filters.dateFrom, filters.dateTo, debouncedSearch, dashboardTz]
  );

  const { data: eventsResponse, isLoading } = useEvents(orgId, eventsParams);
  const { data: eventsSummary } = useEventsSummary(orgId);
  const { exportEvents, isExporting } = useExportEvents(orgId, {
    onQueued: () => setExportQueued(true),
    onError: () => toast.error(EXPORT_FAILED_MESSAGE),
    onSettled: () => setExportQueued(false),
  });

  useEventsPageUpdates({
    onNewEvent: () =>
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "events"] }),
    onEventUpdated: () =>
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "events"] }),
  });

  const showUserCol =
    showEventsUserColumn(currentRole, ownsOrViewsProject) || !!(me?.globalAdmin ?? me?.super_admin);

  const toolFilterOptions = useMemo<EventsToolFilterOption[]>(() => {
    const byTool = eventsSummary?.byTool;
    if (!byTool || Object.keys(byTool).length === 0) return [];
    return Object.keys(byTool)
      .sort()
      .map((slug) => ({ value: slug, label: humanizeToolName(slug) }));
  }, [eventsSummary]);

  const tabEvents: EventRow[] = useMemo(
    () => eventsResponse?.data?.map(toEventRow) ?? [],
    [eventsResponse]
  );

  const filteredAndSortedEvents = useMemo(() => {
    const result = [...tabEvents];

    result.sort((a, b) => {
      let comparison = 0;
      switch (sort) {
        case "created_at":
          comparison =
            new Date(a.created_at || 0).getTime() -
            new Date(b.created_at || 0).getTime();
          break;
        case "tool_name":
          comparison = (a.tool_name || "").localeCompare(b.tool_name || "");
          break;
        case "risk_level":
          comparison =
            (riskLevelOrder[a.risk_level as keyof typeof riskLevelOrder] || 0) -
            (riskLevelOrder[b.risk_level as keyof typeof riskLevelOrder] || 0);
          break;
        case "cost_usd":
          comparison = (a.cost_usd || 0) - (b.cost_usd || 0);
          break;
      }
      return sortDir === "asc" ? comparison : -comparison;
    });

    return result;
  }, [tabEvents, sort, sortDir]);

  const totalPages = eventsResponse?.meta?.total_pages || 1;
  const totalCount = eventsResponse?.meta?.total_count || 0;
  const selectedIndex = selectedId
    ? filteredAndSortedEvents.findIndex((e) => e.id === selectedId)
    : -1;

  const handleFiltersChange = useCallback((f: EventFiltersState) => {
    setFilters(f);
    setPage(1);
  }, []);

  const handleSort = useCallback(
    (field: SortField) => {
      if (sort === field) {
        setSortDir((d) => (d === "asc" ? "desc" : "asc"));
      } else {
        setSort(field);
        setSortDir("desc");
      }
    },
    [sort]
  );

  const handleNavigate = useCallback(
    (direction: "prev" | "next") => {
      if (!selectedId) return;
      const current = filteredAndSortedEvents.findIndex((e) => e.id === selectedId);
      if (current === -1) return;
      const next = direction === "prev" ? current - 1 : current + 1;
      if (next >= 0 && next < filteredAndSortedEvents.length) {
        setSelectedId(filteredAndSortedEvents[next].id);
      }
    },
    [selectedId, filteredAndSortedEvents]
  );

  const handleExport = useCallback(async () => {
    setExportQueued(false);
    const startStr = filters.dateFrom ?? "all";
    const endStr = filters.dateTo ?? new Date().toISOString().split("T")[0];
    try {
      await exportEvents({
        tool_name: filters.tools,
        risk_level: filters.riskLevels,
        event_type: filters.eventTypes,
        start_date: filters.dateFrom,
        end_date: filters.dateTo,
        project_id: projectId,
        repository_id: effectiveRepositoryId,
        tz: dashboardTz,
        search: filters.search || undefined,
        filename: `aixle-insights-events-${startStr}-${endStr}.csv`,
      }, { onQueued: () => setExportQueued(true) });
    } catch (err) {
      toast.error(getApiErrorMessage(err, EXPORT_FAILED_MESSAGE));
    } finally {
      setExportQueued(false);
    }
  }, [filters, exportEvents, projectId, effectiveRepositoryId, dashboardTz]);

  return {
    exportMaxRows: eventsSummary?.exportMaxRows,
    filters: { ...filters, repositoryId: effectiveRepositoryId },
    repositories,
    sort,
    sortDir,
    page,
    setPage,
    pageSize,
    setPageSize,
    selectedId,
    setSelectedId,
    drawerOpen,
    setDrawerOpen,
    exportQueued,
    isLoading,
    isExporting,
    filteredAndSortedEvents,
    toolFilterOptions,
    totalPages,
    totalCount,
    selectedIndex,
    showUserCol,
    handleFiltersChange,
    handleSort,
    handleNavigate,
    handleExport,
  };
}
