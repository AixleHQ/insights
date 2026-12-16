/**
 * API Hooks using TanStack Query
 *
 * These hooks provide data fetching with caching, background refetching,
 * and optimistic updates for all API resources.
 */

import { useQuery, useMutation, useQueryClient, keepPreviousData } from "@tanstack/react-query";
import { useState, useCallback, useEffect, useMemo, useRef } from "react";
import { toast } from "sonner";
import {
  api,
  apiRequest,
  ApiError,
  downloadBlob,
  downloadQueuedEventExport,
  EventExportTimeoutError,
} from "@/lib/api";
import {
  addPendingEventExport,
  getPendingEventExports,
  removePendingEventExport,
} from "@/lib/pendingEventExports";
import { useAuth } from "@/contexts/AuthContext";
import type {
  CurrentUser,
  Organization,
  OrganizationMember,
  Project,
  ProjectWithStats,
  Connector,
  ProjectConnector,
  ToolAccount,
  ToolEvent,
  EventAuditEntry,
  EventsUnmappedActor,
  AttributionRunStatus,
  OrganizationAuditLog,
  ProjectAuditLog,
  UnifiedAuditLog,
  UnifiedPaginatedMeta,
  OverviewStats,
  ActiveUsersResponse,
  DailyStats,
  HourlyStats,
  ToolUsageStats,
  Alert,
  PaginatedResponse,
  RetentionPolicy,
  ProjectRetentionPolicy,
  Invitation,
  InvitationPublic,
  MemberRole,
  Issue,
  JiraProject,
  IssueProviderProject,
  PersonalReportType,
  PersonalExportFormat,
  ToolOverviewStats,
  ToolModelsResponse,
  ToolUsersResponse,
  ToolDailyResponse,
  ToolEventTypesResponse,
  ConnectorSyncStatus,
  ConnectorHealthRollup,
  ModelPricingResponse,
  ModelPricingOverride,
  ModelPricingOverrideInput,
  ModelPricingOverridesResponse,
  RetentionPreview,
  RetentionPurgeLog,
  NotificationRoute,
  MyToolAccountMetadata,
  MyToolStatus,
  McpIngestExchangeData,
  DashboardPeriod,
  ExportRecord,
  ScheduledExport,
  ExportReportType,
  ExportFormat,
  ExportDateRange,
  ExportFrequency,
  ProviderInvoice,
  SeatTimeline,
  InvoiceSummary,
  BillingSummary,
  BillingProviderSlice,
  TokensByProviderResponse,
  BillingModelSlice,
  BillingUserSlice,
  BillingTrendPoint,
  BillingUserDetail,
  BillingHealth,
  BillingProjectSlice,
  CommitsByProject,
  CommitsByUser,
  PrsByProject,
  PrsByUser,
  LinesByProject,
  LinesByUser,
  FeaturesByProject,
  CostCommitSeries,
} from "@/lib/types";
import type { IntegrationProvider } from "@/lib/providers";
import { getDashboardTimezone, setDashboardTimezone } from "@/lib/display-timezone";

// Browser IANA zone for non-stats surfaces. Stats `?tz=` uses getDashboardTimezone()
// (org setting; AIX-447 / AIX-750).
export const clientTimezone =
  typeof Intl !== "undefined" ? Intl.DateTimeFormat().resolvedOptions().timeZone : "UTC";

export function appendTz(url: string): string {
  const sep = url.includes("?") ? "&" : "?";
  return `${url}${sep}tz=${encodeURIComponent(getDashboardTimezone())}`;
}

// Query keys factory
export const queryKeys = {
  user: {
    current: ["user", "current"] as const,
    organizations: ["user", "organizations"] as const,
    settings: ["user", "settings"] as const,
    myToolAccounts: (orgId: string) => ["user", "me", "tool_accounts", orgId] as const,
    myToolStatus: (orgId: string) => ["user", "me", "tool_status", orgId] as const,
  },
  organizations: {
    all: ["organizations"] as const,
    detail: (id: string) => ["organizations", id] as const,
    stats: (id: string) => ["organizations", id, "stats"] as const,
  },
  members: {
    all: (orgId: string, range?: string) =>
      ["organizations", orgId, "members", range ?? "30d"] as const,
    detail: (orgId: string, id: string) => ["organizations", orgId, "members", id] as const,
    events: (orgId: string, id: string, params?: unknown) =>
      ["organizations", orgId, "members", id, "events", params] as const,
    stats: (orgId: string, id: string, range?: string) =>
      ["organizations", orgId, "members", id, "stats", range ?? "30d"] as const,
    dashboardStats: (orgId: string, userId: string, period: string, projectId?: string) =>
      ["organizations", orgId, "members", userId, "dashboard_stats", period, projectId ?? "all"] as const,
    heatmap: (orgId: string, userId: string, projectId?: string) =>
      ["organizations", orgId, "members", userId, "heatmap", getDashboardTimezone(), projectId ?? "all"] as const,
    promptInsights: (orgId: string, userId: string, period: string, projectId?: string) =>
      ["organizations", orgId, "members", userId, "prompt_insights", period, projectId ?? "all"] as const,
    costProfile: (orgId: string, userId: string, period: string) =>
      ["organizations", orgId, "members", userId, "cost_profile", period] as const,
    connectedPrincipals: (orgId: string, userId: string, period: string) =>
      ["organizations", orgId, "members", userId, "connected_principals", period] as const,
    dailyByTool: (orgId: string, userId: string, opts: DailyByToolOpts) =>
      ["organizations", orgId, "members", userId, "daily_by_tool", opts, getDashboardTimezone()] as const,
    dailyByModel: (orgId: string, userId: string, opts: DailyByToolOpts) =>
      ["organizations", orgId, "members", userId, "daily_by_model", opts, getDashboardTimezone()] as const,
    removalPreview: (orgId: string, id: string) =>
      ["organizations", orgId, "members", id, "removal_preview"] as const,
  },
  projects: {
    all: (orgId: string) => ["organizations", orgId, "projects"] as const,
    detail: (id: string) => ["projects", id] as const,
  },
  favorites: {
    all: () => ["favorites"] as const,
  },
  connectors: {
    all: (orgId: string) => ["organizations", orgId, "connectors"] as const,
    detail: (orgId: string, id: string) => ["organizations", orgId, "connectors", id] as const,
    availableRepos: (orgId: string, connectorId: string) =>
      ["organizations", orgId, "connectors", connectorId, "available_repos"] as const,
    availableProjects: (orgId: string, connectorId: string) =>
      ["organizations", orgId, "connectors", connectorId, "available_projects"] as const,
    syncStatus: (orgId: string, connectorId: string) =>
      ["organizations", orgId, "connectors", connectorId, "sync_status"] as const,
    health: (orgId: string) =>
      ["organizations", orgId, "connectors", "health"] as const,
  },
  invoices: {
    all: (orgId: string, trust?: string) =>
      ["organizations", orgId, "invoices", trust ?? "all"] as const,
    detail: (orgId: string, id: string) => ["organizations", orgId, "invoices", id] as const,
    seatTimeline: (orgId: string) => ["organizations", orgId, "invoices", "seat_timeline"] as const,
    summary: (orgId: string, month?: string) =>
      ["organizations", orgId, "invoices", "summary", month ?? "current"] as const,
  },
  issues: {
    all: (projectId: string, filters?: Record<string, unknown>) =>
      ["projects", projectId, "issues", filters] as const,
    detail: (projectId: string, id: string) => ["projects", projectId, "issues", id] as const,
  },
  projectConnectors: {
    all: (projectId: string) => ["projects", projectId, "connectors"] as const,
    detail: (projectId: string, id: string) => ["projects", projectId, "connectors", id] as const,
  },
  toolAccounts: {
    all: (orgId: string) => ["organizations", orgId, "tool_accounts"] as const,
  },
  events: {
    all: (orgId: string, params?: Record<string, unknown>) =>
      ["organizations", orgId, "events", params] as const,
    detail: (orgId: string, id: string) => ["organizations", orgId, "events", id] as const,
    auditTrail: (orgId: string, id: string) =>
      ["organizations", orgId, "events", id, "audit_trail"] as const,
    unattributed: (orgId: string) => ["organizations", orgId, "events", "unattributed"] as const,
    summary: (orgId: string) => ["organizations", orgId, "events", "summary"] as const,
    unmappedActors: (orgId: string) => ["organizations", orgId, "events", "unmapped_actors"] as const,
    attributionStatus: (orgId: string) =>
      ["organizations", orgId, "events", "attribution_status"] as const,
  },
  stats: {
    overview: (orgId: string, projectId?: string, period?: DashboardPeriod) =>
      ["organizations", orgId, "stats", "overview", { projectId, period, tz: getDashboardTimezone() }] as const,
    activeUsers: (orgId: string, projectId?: string, days?: number) =>
      ["organizations", orgId, "stats", "active_users", { projectId, days }] as const,
    daily: (orgId: string, period?: DashboardPeriod, days?: number, granularity?: string, projectId?: string) =>
      ["organizations", orgId, "stats", "daily", { period, days, granularity, projectId, tz: getDashboardTimezone() }] as const,
    hourly: (orgId: string, hours?: number) =>
      ["organizations", orgId, "stats", "hourly", hours] as const,
    riskAlerts: (orgId: string, projectId?: string, period?: DashboardPeriod, userId?: string) =>
      ["organizations", orgId, "stats", "risk_alerts", { projectId, period, userId, tz: getDashboardTimezone() }] as const,
    dailyByModel: (orgId: string, opts: DailyByToolOpts) =>
      ["organizations", orgId, "stats", "daily_by_model", { ...opts, tz: getDashboardTimezone() }] as const,
    toolOverview: (orgId: string, tool: string) =>
      ["organizations", orgId, "stats", "tools", tool, "overview", getDashboardTimezone()] as const,
    toolModels: (orgId: string, tool: string, days?: number, projectId?: string) =>
      ["organizations", orgId, "stats", "tools", tool, "models", days, projectId, getDashboardTimezone()] as const,
    toolUsers: (orgId: string, tool: string, days?: number, projectId?: string) =>
      ["organizations", orgId, "stats", "tools", tool, "users", days, projectId, getDashboardTimezone()] as const,
    toolDaily: (orgId: string, tool: string, days?: number, period?: string, projectId?: string) =>
      ["organizations", orgId, "stats", "tools", tool, "daily", days, period, projectId, getDashboardTimezone()] as const,
    toolEventTypes: (orgId: string, tool: string, days?: number, projectId?: string) =>
      ["organizations", orgId, "stats", "tools", tool, "event_types", days, projectId, getDashboardTimezone()] as const,
    activeTools: (orgId: string) =>
      ["organizations", orgId, "stats", "active_tools"] as const,
    tokensByProvider: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "stats", "tokens_by_provider", { start, end, projectId, provider, tz: clientTimezone }] as const,
  },
  billing: {
    summary: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "summary", { start, end, projectId, provider }] as const,
    byProvider: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "by_provider", { start, end, projectId, provider }] as const,
    coverageByConnector: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "coverage_by_connector", { start, end, projectId, provider }] as const,
    byModel: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "by_model", { start, end, projectId, provider }] as const,
    byUser: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "by_user", { start, end, projectId, provider }] as const,
    trend: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "trend", { start, end, projectId, provider }] as const,
    userDetail: (orgId: string, userId: string, start?: string, end?: string, projectId?: string) =>
      ["organizations", orgId, "billing", "users", userId, { start, end, projectId }] as const,
    reconciliation: (orgId: string, start?: string, end?: string, provider?: string) =>
      ["organizations", orgId, "billing", "reconciliation", { start, end, provider }] as const,
    health: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "health", { start, end, projectId, provider }] as const,
    byProject: (orgId: string, start?: string, end?: string, projectId?: string, provider?: string) =>
      ["organizations", orgId, "billing", "by_project", { start, end, projectId, provider }] as const,
    commitsByProject: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "commits_by_project", { start, end }] as const,
    commitsByUser: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "commits_by_user", { start, end }] as const,
    prsByProject: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "prs_by_project", { start, end }] as const,
    prsByUser: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "prs_by_user", { start, end }] as const,
    linesByProject: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "lines_by_project", { start, end }] as const,
    linesByUser: (orgId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "lines_by_user", { start, end }] as const,
    featuresByProject: (orgId: string, projectId: string, start?: string, end?: string) =>
      ["organizations", orgId, "billing", "features_by_project", { projectId, start, end }] as const,
    costCommitSeries: (orgId: string, filter?: BillingActivityFilter, start?: string, end?: string, provider?: string) =>
      ["organizations", orgId, "billing", "cost_commit_series", { filter, start, end, provider }] as const,
  },
  alerts: {
    all: (orgId: string) => ["organizations", orgId, "alerts"] as const,
  },
  invitations: {
    all: (orgId: string) => ["organizations", orgId, "invitations"] as const,
    detail: (orgId: string, id: string) => ["organizations", orgId, "invitations", id] as const,
    byToken: (token: string) => ["invitations", token] as const,
    check: ["invitations", "check"] as const,
  },
  auditLogs: {
    all: (orgId: string, params?: Record<string, unknown>) =>
      ["organizations", orgId, "audit_logs", params] as const,
  },
  projectAuditLogs: {
    all: (projectId: string, params?: Record<string, unknown>) =>
      ["projects", projectId, "audit_logs", params] as const,
  },
  unifiedAuditLogs: {
    all: (orgId: string, params?: Record<string, unknown>) =>
      ["organizations", orgId, "audit_logs", "unified", params] as const,
  },
  webhookDeliveries: {
    all: (orgId: string) => ["admin", "webhook_deliveries", orgId] as const,
    list: (orgId: string, filters: object) =>
      ["admin", "webhook_deliveries", orgId, "list", filters] as const,
  },
};

// ============================================================================
// User Hooks
// ============================================================================

export function useCurrentUser() {
  const { isAuthenticated, isLoading } = useAuth();
  return useQuery({
    queryKey: queryKeys.user.current,
    queryFn: async () => {
      const response = await api.get<{ data: CurrentUser }>("/users/me");
      return response.data;
    },
    enabled: !isLoading && isAuthenticated,
  });
}

export function useUpdateCurrentUser() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (data: { name?: string; avatar_url?: string | null }) =>
      api.patch<{ data: CurrentUser }>("/users/me", data),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.current });
    },
  });
}

export function useUploadAvatar() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (file: File) => {
      const formData = new FormData();
      formData.append("file", file);
      return apiRequest<{ data: CurrentUser }>("/users/me/avatar", {
        method: "POST",
        body: formData,
      });
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.current });
    },
  });
}

export function useDeleteAvatar() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: () => api.delete<{ data: CurrentUser }>("/users/me/avatar"),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.current });
    },
  });
}

export function useUserOrganizations() {
  return useQuery({
    queryKey: queryKeys.user.organizations,
    queryFn: async () => {
      const response = await api.get<{ data: Organization[] }>("/users/me/organizations");
      return response.data;
    },
  });
}

export function useUserOrganizationsPage({ page, perPage }: { page: number; perPage: number }) {
  return useQuery({
    queryKey: [...queryKeys.user.organizations, "page", page, perPage],
    queryFn: async () => {
      const params = new URLSearchParams({ page: String(page), per_page: String(perPage) });
      return api.get<{ data: Organization[]; meta: PaginationMeta }>(
        `/users/me/organizations?${params.toString()}`,
      );
    },
    placeholderData: keepPreviousData,
  });
}

export function useUpdateUserSetting() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ key, value }: { key: string; value: string }) =>
      api.put<{ data: { key: string; value: string } }>(`/users/me/settings/${key}`, { value }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.current });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.settings });
    },
    onError: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.current });
    },
  });
}

// ============================================================================
// Organization Hooks
// ============================================================================

export function useOrganization(id: string) {
  return useQuery({
    queryKey: queryKeys.organizations.detail(id),
    queryFn: async () => {
      const response = await api.get<{ data: Organization }>(`/organizations/${id}`);
      return response.data;
    },
    enabled: !!id,
  });
}

export function useCreateOrganization() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async (data: { name: string; description?: string }) => {
      // API wraps the resource as `{ data: Organization }`
      const response = await api.post<{ data: Organization }>("/organizations", data);
      return response.data;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.organizations });
      queryClient.invalidateQueries({ queryKey: queryKeys.organizations.all });
    },
  });
}

export function useUpdateOrganization() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ id, data }: { id: string; data: Partial<Organization> }) =>
      api.patch<Organization>(`/organizations/${id}`, data),
    onSuccess: (_, { id }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.organizations.detail(id) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.organizations });
    },
  });
}

export function useLeaveOrganization() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, memberId }: { orgId: string; memberId: string }) =>
      api.delete(`/organizations/${orgId}/members/${memberId}`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.organizations });
      queryClient.invalidateQueries({ queryKey: queryKeys.organizations.all });
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.all(orgId) });
      // Drop cached project detail pages so a bookmarked /projects/:id from the org the
      // user just left re-fetches and gets a 404 instead of serving stale data (AIX-611).
      queryClient.removeQueries({ queryKey: ["projects"] });
    },
  });
}

export function useRetentionPolicy(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "retention_policy"],
    queryFn: async () => {
      const response = await api.get<{ data: RetentionPolicy }>(`/organizations/${orgId}/retention_policy`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useUpdateRetentionPolicy() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, data }: { orgId: string; data: Record<string, string | number | boolean | null> }) =>
      api.patch<{ data: RetentionPolicy }>(`/organizations/${orgId}/retention_policy`, data),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "retention_policy"] });
    },
  });
}

export function useProjectRetentionPolicy(projectId: string) {
  return useQuery({
    queryKey: ["projects", projectId, "retention_policy"],
    queryFn: async () => {
      const response = await api.get<{ data: ProjectRetentionPolicy }>(`/projects/${projectId}/retention_policy`);
      return response.data;
    },
    enabled: !!projectId,
  });
}

export function useUpdateProjectRetentionPolicy() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, data }: { projectId: string; data: Record<string, string | number | boolean | null> }) =>
      api.patch<{ data: ProjectRetentionPolicy }>(`/projects/${projectId}/retention_policy`, data),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "retention_policy"] });
    },
  });
}

export function useRetentionPreview(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "retention_preview"],
    queryFn: async () => {
      const response = await api.get<{ data: RetentionPreview }>(`/organizations/${orgId}/retention_preview`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useRetentionLogs(orgId: string, page = 1) {
  return useQuery({
    queryKey: ["organizations", orgId, "retention_logs", page],
    queryFn: async () => {
      const params = new URLSearchParams({ page: String(page), per_page: "20" });
      return api.get<PaginatedResponse<RetentionPurgeLog>>(
        `/organizations/${orgId}/retention_logs?${params.toString()}`
      );
    },
    enabled: !!orgId,
  });
}

// Organization Settings (key-value store)
export function useOrganizationSettings(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "settings"],
    queryFn: () => api.get<Record<string, unknown>>(`/organizations/${orgId}/settings`),
    enabled: !!orgId,
  });
}

export function useUpdateOrganizationSetting() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, key, value }: { orgId: string; key: string; value: unknown }) =>
      api.put(`/organizations/${orgId}/settings/${key}`, { value }),
    onSuccess: (_, { orgId, key, value }) => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "settings"] });
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "stats"] });
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId] });
      queryClient.invalidateQueries({ queryKey: ["projects"] });
      queryClient.invalidateQueries({ queryKey: ["user", "organizations"] });
      if (key === "timezone") {
        setDashboardTimezone(typeof value === "string" ? value : String(value ?? ""));
      }
    },
  });
}

export function useDeleteOrganizationSetting() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, key }: { orgId: string; key: string }) =>
      api.delete(`/organizations/${orgId}/settings/${key}`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "settings"] });
    },
  });
}

// Project Settings (key-value store)
export interface ProjectSettingEntry {
  key: string;
  value: string;
}

export interface ProjectSettingsResponse {
  data: ProjectSettingEntry[];
}

export function useProjectSettings(projectId: string) {
  return useQuery({
    queryKey: ["projects", projectId, "settings"],
    queryFn: () => api.get<ProjectSettingsResponse>(`/projects/${projectId}/settings`),
    enabled: !!projectId,
    staleTime: 30_000,
  });
}

export function useUpdateProjectSetting() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, key, value }: { projectId: string; key: string; value: string }) =>
      api.put(`/projects/${projectId}/settings/${key}`, { value }),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "settings"] });
    },
  });
}

export function useDeleteProjectSetting() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, key }: { projectId: string; key: string }) =>
      api.delete(`/projects/${projectId}/settings/${key}`),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "settings"] });
    },
  });
}

// ============================================================================
// Organization Members Hooks
// ============================================================================

export function useOrganizationMembers(
  orgId: string,
  options?: { enabled?: boolean; range?: MemberStatsRange }
) {
  const enabled = (options?.enabled ?? true) && !!orgId;
  const range = options?.range ?? "30d";
  return useQuery({
    queryKey: queryKeys.members.all(orgId, range),
    queryFn: async () => {
      const response = await api.get<{ data: OrganizationMember[] }>(
        `/organizations/${orgId}/members?${MEMBER_STATS_RANGE_PARAM[range]}`
      );
      return response.data;
    },
    enabled,
  });
}

export function useInviteMember() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, email, role }: { orgId: string; email: string; role: string }) =>
      api.post<OrganizationMember>(`/organizations/${orgId}/members`, { email, role }),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.members.all(orgId) });
    },
  });
}

export function useUpdateMemberRole() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, memberId, role }: { orgId: string; memberId: string; role: string }) =>
      api.patch<OrganizationMember>(`/organizations/${orgId}/members/${memberId}`, { role }),
    onMutate: async ({ orgId, memberId, role }) => {
      await queryClient.cancelQueries({ queryKey: queryKeys.members.all(orgId) });
      const previous = queryClient.getQueryData<OrganizationMember[]>(queryKeys.members.all(orgId));
      if (previous) {
        queryClient.setQueryData<OrganizationMember[]>(
          queryKeys.members.all(orgId),
          previous.map((m) => (m.id === memberId ? { ...m, role: role as OrganizationMember["role"] } : m))
        );
      }
      return { previous, orgId };
    },
    onError: (_err, _vars, context) => {
      if (context?.previous) {
        queryClient.setQueryData(queryKeys.members.all(context.orgId), context.previous);
      }
    },
    onSettled: (_, __, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.members.all(orgId) });
    },
  });
}

export function useRemoveMember() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, memberId }: { orgId: string; memberId: string }) =>
      api.delete(`/organizations/${orgId}/members/${memberId}`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.members.all(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.all(orgId) });
    },
  });
}

export interface MemberRemovalPreview {
  sole_owner_projects: Array<{ id: string; name: string }>;
  new_owner: { id: string; name: string | null; email: string } | null;
}

export function useMemberRemovalPreview(orgId: string, memberId: string, enabled: boolean) {
  return useQuery({
    queryKey: queryKeys.members.removalPreview(orgId, memberId),
    queryFn: async () => {
      const response = await api.get<{ data: MemberRemovalPreview }>(
        `/organizations/${orgId}/members/${memberId}/removal_preview`
      );
      return response.data;
    },
    enabled: !!orgId && !!memberId && enabled,
  });
}

export interface MemberDetail extends OrganizationMember {
  stats?: {
    total_events: number;
    total_cost: number;
    events_today: number;
    events_this_week: number;
    most_used_tool: string | null;
  };
}

export function useMember(orgId: string, memberId: string) {
  return useQuery({
    queryKey: queryKeys.members.detail(orgId, memberId),
    queryFn: async () => {
      const response = await api.get<{ data: MemberDetail }>(`/organizations/${orgId}/members/${memberId}`);
      return response.data;
    },
    enabled: !!orgId && !!memberId,
  });
}

export function useMemberEvents(orgId: string, memberId: string, params?: EventsParams) {
  return useQuery({
    queryKey: queryKeys.members.events(orgId, memberId, params),
    queryFn: async () => {
      const searchParams = new URLSearchParams();
      if (params) {
        Object.entries(params).forEach(([key, value]) => {
          if (value !== undefined && value !== null && value !== "") {
            searchParams.append(key, String(value));
          }
        });
      }
      const query = searchParams.toString();
      const response = await api.get<PaginatedResponse<ToolEvent>>(
        `/organizations/${orgId}/members/${memberId}/events${query ? `?${query}` : ""}`
      );
      return response;
    },
    enabled: !!orgId && !!memberId,
  });
}

export interface MemberStats {
  total_events: number;
  total_cost: number;
  events_today: number;
  events_this_week: number;
  events_this_month: number;
  most_used_tool: string | null;

  // Token metrics
  tokens: {
    total_in: number;
    total_out: number;
    total: number;
  };

  // Breakdowns
  tool_breakdown: {
    tool: string;
    count: number;
    cost: number;
    tokens_in: number;
    tokens_out: number;
    tokens_total: number;
    price_per_million_input: number;
    price_per_million_output: number;
  }[];
  model_breakdown: {
    model: string;
    count: number;
    cost: number;
    tokens_in: number;
    tokens_out: number;
    tokens_total: number;
    price_per_million_input: number;
    price_per_million_output: number;
  }[];
  daily_activity: { date: string; count: number; tokens: number }[];

  // Related entities
  projects: {
    id: string;
    name: string;
    slug: string;
    from_events?: boolean;
  }[];
  organizations: {
    id: string;
    name: string;
    slug: string;
    role: string;
    is_current: boolean;
  }[];
  tool_accounts: {
    id: string;
    tool_name: string;
    external_username: string | null;
    connection_state: "inactive" | "active" | "waiting_for_connection";
  }[];
}

export type MemberStatsRange = "30d" | "90d" | "1y" | "all";

const MEMBER_STATS_RANGE_PARAM: Record<MemberStatsRange, string> = {
  "30d": "days=30",
  "90d": "days=90",
  "1y": "days=365",
  all: "all_time=true",
};

export function useMemberStats(orgId: string, memberId: string, range: MemberStatsRange = "30d") {
  return useQuery({
    queryKey: queryKeys.members.stats(orgId, memberId, range),
    queryFn: async () => {
      const response = await api.get<MemberStats>(
        appendTz(`/organizations/${orgId}/members/${memberId}/stats?${MEMBER_STATS_RANGE_PARAM[range]}`)
      );
      return response;
    },
    enabled: !!orgId && !!memberId,
  });
}

export interface MemberDashboardToolRow {
  tool_name: string;
  event_count: number;
  tokens_in: number;
  tokens_out: number;
  cache_read_tokens: number;
  cache_write_tokens: number;
  cost_usd: number;
}

export interface MemberDashboardModelRow {
  model: string;
  event_count: number;
  tokens_in: number;
  tokens_out: number;
  cache_read_tokens: number;
  cache_write_tokens: number;
  cost_usd: number;
}

export interface MemberDashboardStats {
  total_events: number;
  total_cost_usd: number;
  billed_cost_usd: number;
  seat_cost_usd: number | null;
  total_tokens_in: number;
  total_tokens_out: number;
  total_cache_read_tokens: number;
  total_cache_write_tokens: number;
  events_change_percent: number | null;
  cost_change_percent: number | null;
  tokens_change_percent: number | null;
  commit_count?: number;
  risk_alerts?: number;
  tool_breakdown: MemberDashboardToolRow[];
  model_breakdown: MemberDashboardModelRow[];
}

export interface MemberHeatmapEntry {
  date: string;
  count: number;
}

export function useMemberDashboardStats(orgId: string, userId: string, period = "30d", projectId?: string) {
  return useQuery({
    queryKey: queryKeys.members.dashboardStats(orgId, userId, period, projectId),
    queryFn: async () => {
      const params = new URLSearchParams({ period });
      if (projectId) params.set("project_id", projectId);
      const response = await api.get<MemberDashboardStats>(
        appendTz(`/organizations/${orgId}/members/${userId}/dashboard_stats?${params}`)
      );
      return response;
    },
    enabled: !!orgId && !!userId,
    staleTime: 60_000,
  });
}

export function useMemberHeatmap(orgId: string, userId: string, projectId?: string) {
  return useQuery({
    queryKey: queryKeys.members.heatmap(orgId, userId, projectId),
    queryFn: async () => {
      const params = new URLSearchParams();
      if (projectId) params.set("project_id", projectId);
      const qs = params.toString();
      const response = await api.get<MemberHeatmapEntry[]>(
        appendTz(`/organizations/${orgId}/members/${userId}/stats/heatmap${qs ? `?${qs}` : ""}`)
      );
      return response;
    },
    enabled: !!orgId && !!userId,
    staleTime: 5 * 60_000,
  });
}

export interface PromptInsightsCallout {
  type: "strength" | "tool" | "opportunity";
  label: string;
  text: string;
}

export interface PromptInsights {
  score: number;
  dimensions: {
    structure: number;
    context: number;
    specificity: number;
  };
  callouts: PromptInsightsCallout[];
}

export function usePromptInsights(orgId: string, userId: string, period = "30d", projectId?: string) {
  return useQuery({
    queryKey: queryKeys.members.promptInsights(orgId, userId, period, projectId),
    queryFn: async () => {
      const params = new URLSearchParams({ period });
      if (projectId) params.set("project_id", projectId);
      const response = await api.get<PromptInsights>(
        appendTz(`/organizations/${orgId}/members/${userId}/prompt_insights?${params}`)
      );
      return response;
    },
    enabled: !!orgId && !!userId,
    staleTime: 60_000,
  });
}

export interface CostProfileMetric {
  value: number | null;
  team_median: number | null;
}

export interface MemberCostProfile {
  blended_cost_per_mtok: CostProfileMetric;
  premium_model_share: CostProfileMetric;
  cache_hit_rate: CostProfileMetric;
}

// Personal "Your cost profile" (spec §3.2): the member's blended $/MTOK, premium share and
// cache-hit rate, each paired with the team median (individual values are never exposed).
export function useMemberCostProfile(orgId: string, userId: string, period = "30d") {
  return useQuery({
    queryKey: queryKeys.members.costProfile(orgId, userId, period),
    queryFn: async () => {
      const response = await api.get<MemberCostProfile>(
        appendTz(`/organizations/${orgId}/members/${userId}/cost_profile?period=${period}`)
      );
      return response;
    },
    enabled: !!orgId && !!userId,
    staleTime: 60_000,
  });
}

export interface ConnectedPrincipal {
  identifier: string;
  source_type: string;
  klass: "runtime" | "billing";
}

// Personal "Connected Tools" org-source rows (spec §3.7): the identifiers by which the org
// recognizes this member (OTEL email, vendor API key, Bedrock role, Cursor admin), each
// with a runtime/billing class chip.
export function useConnectedPrincipals(orgId: string, userId: string, period = "30d") {
  return useQuery({
    queryKey: queryKeys.members.connectedPrincipals(orgId, userId, period),
    queryFn: async () => {
      const response = await api.get<{ data: ConnectedPrincipal[] }>(
        appendTz(`/organizations/${orgId}/members/${userId}/connected_principals?period=${period}`)
      );
      return response.data;
    },
    enabled: !!orgId && !!userId,
    staleTime: 60_000,
  });
}

// ============================================================================
// Projects Hooks
// ============================================================================

export function useProjects(orgId: string) {
  return useQuery({
    queryKey: queryKeys.projects.all(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: ProjectWithStats[] }>(`/organizations/${orgId}/projects`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useProject(id: string, options?: { refetchInterval?: number | false }) {
  return useQuery({
    queryKey: queryKeys.projects.detail(id),
    queryFn: async () => {
      const response = await api.get<{ data: ProjectWithStats }>(`/projects/${id}`);
      return response.data;
    },
    enabled: !!id,
    // Access can be revoked instantly (leave/remove org). Never trust a fresh cache
    // window here — always revalidate on mount/focus so a former member gets 404
    // instead of a stale project detail (AIX-611).
    staleTime: 0,
    refetchOnMount: "always",
    refetchOnWindowFocus: true,
    refetchInterval: options?.refetchInterval,
  });
}

export function useCreateProject() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ orgId, data }: { orgId: string; data: Partial<Project> }) => {
      const response = await api.post<{ data: Project }>(`/organizations/${orgId}/projects`, data);
      return response.data;
    },
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.all(orgId) });
    },
  });
}

export function useUpdateProject() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ id, data }: { id: string; data: Partial<Project> }) => {
      const response = await api.patch<{ data: Project }>(`/projects/${id}`, data);
      return response.data;
    },
    onSuccess: (_, { id }) => {
      const cached = queryClient.getQueryData<ProjectWithStats>(queryKeys.projects.detail(id));
      const orgId = cached?.organization_id ?? cached?.organizationId;
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.detail(id) });
      if (orgId) {
        queryClient.invalidateQueries({ queryKey: queryKeys.projects.all(orgId) });
      }
      queryClient.invalidateQueries({ queryKey: ["organizations"] });
    },
  });
}

export function useDeleteProject() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (id: string) => api.delete(`/projects/${id}`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects"] });
      queryClient.invalidateQueries({ queryKey: ["organizations"] });
    },
  });
}

// ============================================================================
// Favorites Hooks
// ============================================================================

export interface FavoriteProject {
  id: string;
  name: string;
  /** Owning organization; null for personal projects. Optional on optimistic rows. */
  organization?: { id: string; name: string } | null;
}

export function useFavoriteProjects() {
  return useQuery({
    queryKey: queryKeys.favorites.all(),
    queryFn: async () => {
      const response = await api.get<{ data: FavoriteProject[] }>("/users/me/favorites");
      return response.data;
    },
    staleTime: 5 * 60_000,
  });
}

export function useToggleFavorite() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ id, favorited }: { id: string; name: string; favorited: boolean; organization?: FavoriteProject["organization"] }) =>
      favorited
        ? api.delete(`/projects/${id}/favorite`)
        : api.post(`/projects/${id}/favorite`),
    onMutate: async ({ id, name, favorited, organization }) => {
      await queryClient.cancelQueries({ queryKey: queryKeys.favorites.all() });
      const previous = queryClient.getQueryData<FavoriteProject[]>(queryKeys.favorites.all());
      queryClient.setQueryData<FavoriteProject[]>(queryKeys.favorites.all(), (old = []) =>
        favorited ? old.filter((f) => f.id !== id) : [...old, { id, name, organization }],
      );
      return { previous };
    },
    onError: (_err, _vars, context) => {
      if (context?.previous !== undefined) {
        queryClient.setQueryData(queryKeys.favorites.all(), context.previous);
      }
    },
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.favorites.all() });
    },
  });
}

// Project stats for activity charts
export interface ProjectStatsData {
  date: string;
  eventCount: number;
  costUsd: number;
}

export interface ProjectStatsResponse {
  daily: ProjectStatsData[];
  totalEvents: number;
  totalCost: number;
  totalTokensIn: number;
  totalTokensOut: number;
  previousPeriod?: {
    totalEvents: number;
    totalCost: number;
  };
}

export function useProjectStats(projectId: string, days = 30, enabled = true) {
  return useQuery({
    queryKey: ["projects", projectId, "stats", days, getDashboardTimezone()],
    queryFn: () => api.get<ProjectStatsResponse>(appendTz(`/projects/${projectId}/stats?days=${days}`)),
    enabled: !!projectId && enabled,
  });
}

// Project daily by tool for stacked bar chart
export function useProjectDailyByTool(
  projectId: string,
  days = 30,
  granularity: "day" | "month" = "day",
  enabled = true
) {
  return useQuery({
    queryKey: ["projects", projectId, "stats", "daily_by_tool", days, granularity, getDashboardTimezone()],
    queryFn: () => {
      const p = new URLSearchParams({ days: String(days), granularity });
      return api.get<DailyByToolResponse>(appendTz(`/projects/${projectId}/stats/daily_by_tool?${p}`));
    },
    enabled: !!projectId && enabled,
  });
}

export interface ProjectRepositoryStat {
  repositoryId: string;
  name: string | null;
  fullName: string | null;
  gitRemoteUrl: string | null;
  isPrimary: boolean;
  /** Visibility-only secondary link: shown, but never counted in this project's totals. */
  linked: boolean;
  /** Current primary project of the repository; null when it has none. */
  primaryProject: { id: string; name: string } | null;
  eventCount: number;
  tokensTotal: number;
  costUsd: number;
  lastEventAt: string | null;
}

export interface ProjectStatsByRepositoryResponse {
  data: ProjectRepositoryStat[];
  /** Totals over primary repositories only, computed by the API. */
  meta?: { totals: { eventCount: number; tokensTotal: number; costUsd: number } };
}

// Per-repository usage breakdown for a project over a rolling window.
export function useProjectStatsByRepository(projectId: string, days = 30, enabled = true) {
  return useQuery({
    queryKey: ["projects", projectId, "stats", "by_repository", days, getDashboardTimezone()],
    queryFn: () =>
      api.get<ProjectStatsByRepositoryResponse>(
        appendTz(`/projects/${projectId}/stats/by_repository?days=${days}`)
      ),
    enabled: !!projectId && enabled,
  });
}

// Project members
interface RawProjectMember {
  id: string;
  userId: string;
  email: string;
  name: string | null;
  avatarUrl: string | null;
  role: string;
  joinedAt: string;
  createdById?: string | null;
  // Stats merged after Alba serialisation — snake_case because they bypass transform_keys :lower_camel
  total_events?: number;
  total_cost?: number;
  last_active_at?: string | null;
  cli_connected?: boolean;
  /** Present if the API ever sends camelCase stats alongside membership fields */
  totalEvents?: number;
  totalCost?: number;
  lastActiveAt?: string | null;
  cliConnected?: boolean;
}

export interface ProjectMember {
  id: string;
  userId: string;
  email: string;
  name: string | null;
  avatarUrl: string | null;
  role: string;
  joinedAt: string;
  createdById?: string | null;
  totalEvents: number;
  totalCost: number;
  lastActiveAt: string | null;
  cliConnected?: boolean;
}

export function useProjectMembers(projectId: string) {
  return useQuery({
    queryKey: ["projects", projectId, "members"],
    queryFn: async () => {
      const response = await api.get<{ data: RawProjectMember[] }>(`/projects/${projectId}/members`);
      return response.data.map((m): ProjectMember => ({
        ...m,
        totalEvents: m.total_events ?? m.totalEvents ?? 0,
        totalCost: m.total_cost ?? m.totalCost ?? 0,
        lastActiveAt: m.last_active_at ?? m.lastActiveAt ?? null,
        cliConnected: m.cli_connected ?? m.cliConnected,
      }));
    },
    enabled: !!projectId,
  });
}

export function useAddProjectMember(projectId: string, orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (data: { user_id: string; role: string }) =>
      api.post<{ data: ProjectMember }>(`/projects/${projectId}/members`, data),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members"] });
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members", "stats"] });
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "stats", "overview"],
      });
    },
  });
}

export function useUpdateProjectMember(projectId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ id, role }: { id: string; role: string }) =>
      api.patch<{ data: ProjectMember }>(`/projects/${projectId}/members/${id}`, { role }),
    onSuccess: () => {
      // Prefix also covers ["projects", projectId, "members", "stats"]: a role
      // change moves the author in or out of Unattributed (AIX-861).
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members"] });
    },
  });
}

// AIX-861: assign an Unattributed author's project events to them by making
// them a project member. Attribution is evaluated at read time, so membership
// is all it takes — an existing viewer row is promoted, otherwise one is added.
export function useAssignUnattributedAuthor(projectId: string, orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (author: Pick<UnattributedAuthor, "userId" | "role">) =>
      author.role
        ? api.patch<{ data: ProjectMember }>(`/projects/${projectId}/members/${author.userId}`, { role: "member" })
        : api.post<{ data: ProjectMember }>(`/projects/${projectId}/members`, { user_id: author.userId, role: "member" }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members"] });
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "events"] });
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "stats", "overview"] });
    },
  });
}

export function useRemoveProjectMember(projectId: string, orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      api.delete(`/projects/${projectId}/members/${id}`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members"] });
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "members", "stats"] });
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "stats", "overview"],
      });
    },
  });
}

export interface ProjectMemberStat {
  // userId/email/role are null for the synthetic "Unattributed" row that carries
  // usage from non-contributor authors (AIX-861).
  userId: string | null;
  email: string | null;
  name: string | null;
  role: string | null;
  eventCount: number;
  inputTokens: number;
  outputTokens: number;
  costUsd: number;
  lastEventAt: string | null;
  primaryTool: string | null;
  // Only on the Unattributed row: the authors folded into it.
  authors?: UnattributedAuthor[];
}

// A non-contributor author behind the Unattributed row (AIX-861). `role` is
// their current project membership (a viewer) or null when not on the project.
export interface UnattributedAuthor {
  userId: string;
  email: string;
  name: string | null;
  role: string | null;
  assignable: boolean;
  eventCount: number;
  inputTokens: number;
  outputTokens: number;
  costUsd: number;
  lastEventAt: string | null;
  primaryTool: string | null;
}

const PROJECT_MEMBER_STATS_RANGE_PARAM: Record<MemberStatsRange, string> = {
  "30d": "days=30",
  "90d": "days=90",
  "1y": "days=365",
  all: "all_time=true",
};

// Pass enabled=false for non-project-owners — the API returns 403 for plain members.
export function useProjectMemberStats(
  projectId: string,
  range: MemberStatsRange = "30d",
  enabled = true
) {
  return useQuery({
    queryKey: ["projects", projectId, "members", "stats", range],
    queryFn: async () => {
      const res = await api.get<{ data: ProjectMemberStat[] }>(
        appendTz(`/projects/${projectId}/members/stats?${PROJECT_MEMBER_STATS_RANGE_PARAM[range]}`)
      );
      return res.data;
    },
    enabled: !!projectId && enabled,
  });
}

// Notification routes
export function useNotificationRoutes(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "notification_routes"],
    queryFn: async () => {
      const response = await api.get<{ data: NotificationRoute[] }>(
        `/organizations/${orgId}/notification_routes`
      );
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useCreateNotificationRoute(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      notification_type: NotificationRoute["notificationType"];
      recipient_type: NotificationRoute["recipientType"];
      recipient_role?: MemberRole | null;
      recipient_user_id?: string | null;
      enabled: boolean;
    }) =>
      api.post<{ data: NotificationRoute }>(
        `/organizations/${orgId}/notification_routes`,
        { notification_route: data }
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "notification_routes"] });
    },
  });
}

export function useUpdateNotificationRoute(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ id, ...data }: { id: string; enabled?: boolean }) =>
      api.patch<{ data: NotificationRoute }>(
        `/organizations/${orgId}/notification_routes/${id}`,
        { notification_route: data }
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "notification_routes"] });
    },
  });
}

export function useDeleteNotificationRoute(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      api.delete(`/organizations/${orgId}/notification_routes/${id}`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "notification_routes"] });
    },
  });
}

// Project repositories
export interface ProjectRepository {
  id: string;
  name: string;
  fullName: string;
  provider: string;
  url: string | null;
  gitRemoteUrl: string | null;
  lastSyncAt: string | null;
  isActive: boolean;
  isPrimary: boolean;
}

export function useProjectRepositories(projectId: string) {
  return useQuery({
    queryKey: ["projects", projectId, "repositories"],
    queryFn: async () => {
      const response = await api.get<{ data: ProjectRepository[] }>(`/projects/${projectId}/repositories`);
      return response.data;
    },
    enabled: !!projectId,
  });
}

export interface AvailableRepository {
  externalId: string;
  name: string;
  fullName: string;
  htmlUrl: string;
  defaultBranch: string;
  isPrivate: boolean;
  alreadyLinked: boolean;
}

export function useAvailableRepos(orgId: string, connectorId: string, enabled = true) {
  return useQuery({
    queryKey: queryKeys.connectors.availableRepos(orgId, connectorId),
    queryFn: async () => {
      const response = await api.get<{ data: AvailableRepository[] }>(
        `/organizations/${orgId}/connectors/${connectorId}/available_repos`
      );
      return response.data;
    },
    enabled: !!orgId && !!connectorId && enabled,
  });
}

export type ConnectRepoInput =
  | {
      organization_connector_id: string;
      external_id: string;
      name: string;
      full_name: string;
      url: string;
      default_branch: string;
      is_private: boolean;
    }
  | {
      git_remote_url: string;
      name: string;
      full_name: string;
    };

export function useConnectRepo(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (data: ConnectRepoInput) =>
      api.post<{ data: ProjectRepository }>(`/projects/${projectId}/repositories`, data),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId] });
    },
  });
}

export function useDisconnectRepo(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (repoId: string) => api.delete(`/projects/${projectId}/repositories/${repoId}`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId] });
    },
  });
}

/**
 * Link a repository to a project by projectId supplied at call time (rather than
 * hook time). Needed for flows that create a project and then link additional
 * repositories in the same submit — the project id doesn't exist when the hook
 * is instantiated.
 */
export function useLinkRepoToProject() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, data }: { projectId: string; data: ConnectRepoInput }) =>
      api.post<{ data: ProjectRepository }>(`/projects/${projectId}/repositories`, data),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId] });
    },
  });
}

// ============================================================================
// Connectors Hooks
// ============================================================================

function invalidateConnectorsList(
  queryClient: ReturnType<typeof useQueryClient>,
  orgId: string,
) {
  return queryClient.invalidateQueries({
    queryKey: queryKeys.connectors.all(orgId),
    exact: true,
  });
}

function invalidateConnectorsListAndHealth(
  queryClient: ReturnType<typeof useQueryClient>,
  orgId: string,
) {
  void invalidateConnectorsList(queryClient, orgId);
  void queryClient.invalidateQueries({ queryKey: queryKeys.connectors.health(orgId) });
}

// The list is owner-only on the API (US 31); callers pass `enabled: false` for non-owners.
export function useConnectors(orgId: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.connectors.all(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: Connector[] }>(`/organizations/${orgId}/connectors`);
      return response.data;
    },
    enabled: !!orgId && (options?.enabled ?? true),
    // POST /sync returns before the Sidekiq job finishes; status stays "testing" until mark_synced!.
    // Poll so /integrations/connected updates when the job completes (or errors).
    refetchInterval: (query) => {
      const data = query.state.data as Connector[] | undefined;
      if (!data?.length) return false;
      return data.some((c) => c.status === "testing") ? 3_000 : false;
    },
  });
}

export function useConnectorHealth(
  orgId: string,
  options?: { enabled?: boolean; refetchInterval?: number | false }
) {
  return useQuery({
    queryKey: queryKeys.connectors.health(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: ConnectorHealthRollup }>(
        `/organizations/${orgId}/connectors/health`
      );
      return response.data;
    },
    enabled: !!orgId && (options?.enabled ?? true),
    staleTime: 60_000,
    refetchInterval: options?.refetchInterval || false,
  });
}

export function useConnectorAuthorizeUrl(orgId: string, provider: string) {
  return useQuery({
    queryKey: ["connectors", "authorize", orgId, provider],
    queryFn: () =>
      api.get<{ url: string }>(`/organizations/${orgId}/connectors/authorize/${provider}`),
    enabled: false, // Only fetch when explicitly called
  });
}

export function useCreateConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      code,
      connectorType,
      label,
    }: {
      orgId: string;
      code: string;
      connectorType: string;
      label?: string;
    }) =>
      api.post<{ data: Connector }>(`/organizations/${orgId}/connectors/callback`, {
        code,
        connector_type: connectorType,
        ...(label ? { label } : {}),
      }, {
        // Rails sets current_organization from this header only (see ApplicationController#set_current_organization);
        // the :organization_id path segment is not used for org context. Global api.ts also adds the header when
        // currentOrgId is set — this explicit value covers OAuth return paths where OrgContext may not have synced yet.
        headers: {
          "X-Organization-ID": orgId,
        },
      }),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useConnectWithApiKey() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      connectorType,
      apiKey,
      label,
    }: {
      orgId: string;
      connectorType: string;
      apiKey: string;
      label?: string;
    }) =>
      api.post<Connector>(`/organizations/${orgId}/connectors`, {
        connector_type: connectorType,
        access_token: apiKey,
        ...(label ? { label } : {}),
      }),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useCreateEmailInvoiceConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      inboxLocalPart,
      label,
    }: {
      orgId: string;
      inboxLocalPart?: string;
      label?: string;
    }) =>
      api.post<Connector>(`/organizations/${orgId}/connectors`, {
        connector_type: "email_invoice",
        ...(inboxLocalPart?.trim()
          ? { config: { inbox_local_part: inboxLocalPart.trim() } }
          : {}),
        ...(label?.trim() ? { label: label.trim() } : {}),
      }),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useConnectCredentialless() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      connectorType,
      label,
    }: {
      orgId: string;
      connectorType: string;
      label?: string;
    }) =>
      api.post<{ data: Connector }>(`/organizations/${orgId}/connectors`, {
        connector_type: connectorType,
        ...(label ? { label } : {}),
      }),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useSendTestInvoiceEmail() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: { success: boolean; message?: string; error?: string; invoice_id?: string | null } }>(
        `/organizations/${orgId}/connectors/${connectorId}/send_test`,
      ),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useRegenerateInboxToken() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: Connector }>(
        `/organizations/${orgId}/connectors/${connectorId}/regenerate_token`,
      ),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useRegenerateConnectorToken() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: Connector }>(
        `/organizations/${orgId}/connectors/${connectorId}/regenerate_token`,
      ),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useDisableConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: Connector }>(
        `/organizations/${orgId}/connectors/${connectorId}/disable`,
      ),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useEnableConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: Connector }>(
        `/organizations/${orgId}/connectors/${connectorId}/enable`,
      ),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export interface InboxStatus {
  self_test_passed: boolean;
  inbound_received_count: number;
  last_inbound_received_at?: string | null;
}

export function useInboxStatus(
  orgId: string,
  connectorId: string | null,
  options?: { enabled?: boolean; refetchInterval?: number | false },
) {
  return useQuery({
    queryKey: ["connectors", "inbox_status", orgId, connectorId],
    queryFn: async () => {
      const response = await api.get<{ data: InboxStatus }>(
        `/organizations/${orgId}/connectors/${connectorId}/inbox_status`,
      );
      return response.data;
    },
    enabled: !!orgId && !!connectorId && (options?.enabled ?? true),
    refetchInterval: options?.refetchInterval ?? false,
  });
}

// Ingested provider invoices (AIX-821). List, detail, seat timeline, and
// authorized download URLs for the original .eml + PDF attachments.
export function useProviderInvoices(
  orgId: string,
  trust?: string,
  options?: { enabled?: boolean },
) {
  return useQuery({
    queryKey: queryKeys.invoices.all(orgId, trust),
    queryFn: async () => {
      const query = trust ? `?trust=${encodeURIComponent(trust)}` : "";
      const response = await api.get<{ data: ProviderInvoice[] }>(
        `/organizations/${orgId}/invoices${query}`,
      );
      return response.data;
    },
    enabled: !!orgId && (options?.enabled ?? true),
    // Newly forwarded invoices arrive out-of-band; poll while the panel is open.
    refetchInterval: 30_000,
  });
}

export function useProviderInvoice(
  orgId: string,
  invoiceId: string | null,
  options?: { enabled?: boolean },
) {
  return useQuery({
    queryKey: queryKeys.invoices.detail(orgId, invoiceId ?? ""),
    queryFn: async () => {
      const response = await api.get<{ data: ProviderInvoice }>(
        `/organizations/${orgId}/invoices/${invoiceId}`,
      );
      return response.data;
    },
    enabled: !!orgId && !!invoiceId && (options?.enabled ?? true),
  });
}

export function useSeatTimeline(orgId: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.invoices.seatTimeline(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: SeatTimeline }>(
        `/organizations/${orgId}/invoices/seat_timeline`,
      );
      return response.data;
    },
    enabled: !!orgId && (options?.enabled ?? true),
    refetchInterval: 30_000,
  });
}

export function useInvoiceSummary(orgId: string, month?: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.invoices.summary(orgId, month),
    queryFn: async () => {
      const query = month ? `?month=${encodeURIComponent(month)}` : "";
      const response = await api.get<{ data: InvoiceSummary }>(
        `/organizations/${orgId}/invoices/summary${query}`,
      );
      return response.data;
    },
    enabled: !!orgId && (options?.enabled ?? true),
    refetchInterval: 30_000,
  });
}

// Manually vouch for a held invoice so its cost is billed. Invalidates the list,
// the invoice detail, and the monthly summary so the split total re-settles.
export function useVerifyInvoice() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, invoiceId }: { orgId: string; invoiceId: string }) =>
      api.patch<{ data: ProviderInvoice }>(
        `/organizations/${orgId}/invoices/${invoiceId}/verify`,
      ),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "invoices"] });
    },
  });
}

// Downloads for the authorized source documents. Uses downloadBlob so the
// bearer token + X-Organization-ID travel with the request — the raw MIME is
// decrypted on the fly server-side, never a presigned URL over ciphertext.
export function useDownloadInvoiceOriginal() {
  return useMutation({
    mutationFn: ({ orgId, invoiceId, filename }: { orgId: string; invoiceId: string; filename: string }) =>
      downloadBlob(
        `/organizations/${orgId}/invoices/${invoiceId}/original`,
        filename,
        "message/rfc822",
        orgId,
      ),
  });
}

export function useDownloadInvoiceAttachment() {
  return useMutation({
    mutationFn: ({
      orgId,
      invoiceId,
      index,
      filename,
      contentType,
    }: {
      orgId: string;
      invoiceId: string;
      index: number;
      filename: string;
      contentType?: string;
    }) =>
      downloadBlob(
        `/organizations/${orgId}/invoices/${invoiceId}/attachments/${index}`,
        filename,
        contentType ?? "application/octet-stream",
        orgId,
      ),
  });
}

/**
 * Reads the OTLP ingest token back for an organization owner. A mutation rather than a
 * query so the secret never lands in the shared query cache; callers should `reset()`
 * once they have used it.
 */
export function useRevealConnectorToken() {
  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.get<{ data: { ingestToken: string } }>(
        `/organizations/${orgId}/connectors/${connectorId}/ingest_token`
      ),
  });
}

// Project-scoped "OTLP connected in the org" signal, readable by any project reader (unlike the
// owner-only org connector list). Failures resolve to undefined so callers hide the entry point.
export function useProjectOtelStatus(projectId: string, enabled = true) {
  return useQuery({
    queryKey: ["projects", projectId, "otel_status"] as const,
    queryFn: () =>
      api.get<{ data: { connected: boolean } }>(`/projects/${projectId}/connectors/otel_status`),
    enabled: !!projectId && enabled,
    // Owner may connect/disconnect OTLP from another page; always refetch on mount.
    staleTime: 0,
    retry: false,
    select: (d) => d.data.connected,
  });
}

// Project-level copy of the org OTLP ingest token. Backend gates by project role
// (owner/member yes, viewer no — AIX-864); the token is never returned to a viewer.
export function useRevealProjectOtelToken() {
  return useMutation({
    mutationFn: ({ projectId }: { projectId: string }) =>
      api.get<{ data: { ingestToken: string } }>(
        `/projects/${projectId}/connectors/otel_ingest_token`
      ),
  });
}

export function useSyncConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post(`/organizations/${orgId}/connectors/${connectorId}/sync`),
    onSettled: (_, __, { orgId }) => {
      void invalidateConnectorsListAndHealth(queryClient, orgId);
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.all(orgId) });
      queryClient.invalidateQueries({ queryKey: ["projects"] });
    },
  });
}

export function useDeleteConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.delete(`/organizations/${orgId}/connectors/${connectorId}`),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useUpdateConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      connectorId,
      data,
    }: {
      orgId: string;
      connectorId: string;
      data: Record<string, unknown>;
    }) => api.patch(`/organizations/${orgId}/connectors/${connectorId}`, data),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useConnectWithWebhook() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      webhookUrl,
      channelLabel,
    }: {
      orgId: string;
      webhookUrl: string;
      channelLabel?: string;
    }) =>
      api.post<Connector>(`/organizations/${orgId}/connectors`, {
        connector_type: "slack",
        access_token: webhookUrl,
        ...(channelLabel ? { external_account_name: channelLabel } : {}),
      }),
    onSuccess: (_, { orgId }) => {
      void invalidateConnectorsList(queryClient, orgId);
    },
  });
}

export function useTestConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, connectorId }: { orgId: string; connectorId: string }) =>
      api.post<{ data: { success: boolean; message?: string; error?: string } }>(
        `/organizations/${orgId}/connectors/${connectorId}/test`
      ),
    onSettled: (_, __, { orgId }) => {
      void invalidateConnectorsListAndHealth(queryClient, orgId);
      // A test/sync may have ingested new invoices — refresh the invoice views too.
      void queryClient.invalidateQueries({ queryKey: ["organizations", orgId, "invoices"] });
    },
  });
}

// ============================================================================
// Project Connectors Hooks
// ============================================================================

export function useProjectConnectors(projectId: string) {
  return useQuery({
    queryKey: queryKeys.projectConnectors.all(projectId),
    queryFn: async () => {
      const response = await api.get<{ data: ProjectConnector[] }>(`/projects/${projectId}/connectors`);
      return response.data;
    },
    enabled: !!projectId,
    // Sync returns before AiUsageSyncJob finishes; status stays "testing" until the job marks the
    // connector connected or errored (AIX-885). Poll so the tab updates when it completes.
    refetchInterval: (query) =>
      projectConnectorsPollInterval(query.state.data as ProjectConnector[] | undefined),
  });
}

const PROJECT_CONNECTOR_POLL_MS = 3_000;
// A sync still "testing" after this long never got picked up (e.g. Sidekiq down); stop polling
// instead of hammering the API forever. Sync connectors again re-queues it.
const PROJECT_CONNECTOR_STALE_SYNC_MS = 10 * 60_000;

export function projectConnectorsPollInterval(
  connectors: ProjectConnector[] | undefined,
  now: number = Date.now()
): number | false {
  const syncing = connectors?.some((c) => {
    if (c.status !== "testing") return false;
    const startedAt = Date.parse(c.updatedAt ?? c.updated_at ?? "");
    return Number.isNaN(startedAt) || now - startedAt < PROJECT_CONNECTOR_STALE_SYNC_MS;
  });
  return syncing ? PROJECT_CONNECTOR_POLL_MS : false;
}

export function useProjectConnectWithApiKey() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      projectId,
      connectorType,
      apiKey,
    }: {
      projectId: string;
      connectorType: string;
      apiKey: string;
    }) =>
      api.post<ProjectConnector>(`/projects/${projectId}/connectors`, {
        connector_type: connectorType,
        access_token: apiKey,
      }),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
    },
  });
}

export function useProjectConnectWithSlack() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      projectId,
      webhookUrl,
      channelLabel,
    }: {
      projectId: string;
      webhookUrl: string;
      channelLabel?: string;
    }) =>
      api.post<ProjectConnector>(`/projects/${projectId}/connectors`, {
        connector_type: "slack",
        access_token: webhookUrl,
        ...(channelLabel ? { label: channelLabel } : {}),
      }),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
    },
  });
}

export function useProjectDeleteConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, connectorId }: { projectId: string; connectorId: string }) =>
      api.delete(`/projects/${projectId}/connectors/${connectorId}`),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
    },
  });
}

export function useProjectSyncConnectors(projectId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: () =>
      api.post<{ data: ProjectConnector[] }>(`/projects/${projectId}/connectors/sync_all`),
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.detail(projectId) });
    },
  });
}

export function useProjectTestConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ projectId, connectorId }: { projectId: string; connectorId: string }) =>
      api.post<{ data: { success: boolean; message?: string; error?: string } }>(
        `/projects/${projectId}/connectors/${connectorId}/test`
      ),
    onSettled: (_, __, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
    },
  });
}

export function useProjectUpdateConnector() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      projectId,
      connectorId,
      data,
    }: {
      projectId: string;
      connectorId: string;
      data: Record<string, unknown>;
    }) => api.patch<ProjectConnector>(`/projects/${projectId}/connectors/${connectorId}`, data),
    onSuccess: (_, { projectId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projectConnectors.all(projectId) });
    },
  });
}

// ============================================================================
// Tool Accounts Hooks
// ============================================================================

export function useToolAccounts(orgId: string) {
  return useQuery({
    queryKey: queryKeys.toolAccounts.all(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: ToolAccount[] }>(`/organizations/${orgId}/tool_accounts`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useCreateToolAccount() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      toolName,
      externalUserId,
      externalUsername,
      accessToken,
    }: {
      orgId: string;
      toolName: string;
      externalUserId?: string;
      externalUsername?: string;
      accessToken?: string;
    }) =>
      api.post<{ data: ToolAccount }>(`/organizations/${orgId}/tool_accounts`, {
        tool_name: toolName,
        ...(externalUserId !== undefined && { external_user_id: externalUserId }),
        ...(externalUsername !== undefined && { external_username: externalUsername }),
        ...(accessToken !== undefined && { access_token: accessToken }),
      }),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.toolAccounts.all(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolAccounts(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolStatus(orgId) });
    },
  });
}

export function useDeleteToolAccount() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, accountId }: { orgId: string; accountId: string }) =>
      api.delete(`/organizations/${orgId}/tool_accounts/${accountId}`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.toolAccounts.all(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolAccounts(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolStatus(orgId) });
    },
  });
}

export function useUpdateToolAccount() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      orgId,
      accountId,
      connectionState,
      accessToken,
    }: {
      orgId: string;
      accountId: string;
      connectionState?: "inactive" | "active" | "waiting_for_connection";
      accessToken?: string;
    }) =>
      api.patch<{ data: ToolAccount }>(`/organizations/${orgId}/tool_accounts/${accountId}`, {
        ...(connectionState !== undefined && { connection_state: connectionState }),
        ...(accessToken !== undefined && { access_token: accessToken }),
      }),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.toolAccounts.all(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolAccounts(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolStatus(orgId) });
    },
  });
}

export function useRegenerateIngestToken() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, accountId }: { orgId: string; accountId: string }) =>
      api.post<{ data: ToolAccount }>(`/organizations/${orgId}/tool_accounts/${accountId}/regenerate_token`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.toolAccounts.all(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolAccounts(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolStatus(orgId) });
    },
  });
}

export function useMyToolAccounts(orgId: string) {
  return useQuery({
    queryKey: queryKeys.user.myToolAccounts(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: MyToolAccountMetadata[] }>("/users/me/tool_accounts", {
        headers: { "X-Organization-ID": orgId },
      });
      return response.data;
    },
    enabled: !!orgId,
    staleTime: 60_000,
  });
}

export function useMcpIngestExchange() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ toolName, orgId }: { toolName: string; orgId: string }) => {
      const response = await api.post<{ data: McpIngestExchangeData }>(
        "/integrations/mcp/exchange",
        {
          tool_name: toolName,
        },
        {
          headers: { "X-Organization-ID": orgId },
        }
      );
      return response.data;
    },
    onSuccess: (_data, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolAccounts(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.user.myToolStatus(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.toolAccounts.all(orgId) });
    },
  });
}

// ============================================================================
// Events Hooks
// ============================================================================

export type EventSortBy = "occurred_at" | "cost_usd" | "tokens_in" | "tool_name" | "risk_level";
export type EventSortDirection = "asc" | "desc";

export interface EventsParams {
  [key: string]: string | number | string[] | undefined;
  page?: number;
  per_page?: number;
  tool_name?: string | string[];
  risk_level?: string | string[];
  event_type?: string | string[];
  /** Repository UUID or `none`. */
  repository_id?: string | string[];
  start_date?: string;
  end_date?: string;
  user_id?: string;
  project_id?: string | string[];
  sort_by?: EventSortBy;
  direction?: EventSortDirection;
  search?: string;
}

/** Serializes query values; arrays become comma-separated. */
export function appendQueryParam(
  params: URLSearchParams,
  key: string,
  value: string | number | string[] | undefined
): void {
  if (value === undefined || value === null || value === "") return;
  if (Array.isArray(value)) {
    if (value.length === 0) return;
    params.append(key, value.join(","));
    return;
  }
  params.append(key, String(value));
}

export function useEvents(orgId: string, params?: EventsParams, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.events.all(orgId, params),
    queryFn: () => {
      const searchParams = new URLSearchParams();
      if (params) {
        Object.entries(params).forEach(([key, value]) => {
          appendQueryParam(searchParams, key, value);
        });
      }
      const query = searchParams.toString();
      return api.get<PaginatedResponse<ToolEvent>>(
        `/organizations/${orgId}/events${query ? `?${query}` : ""}`
      );
    },
    enabled: options?.enabled !== false && !!orgId,
    staleTime: 30_000,
  });
}

export function useEvent(orgId: string, id: string, projectId?: string) {
  return useQuery({
    queryKey: [...queryKeys.events.detail(orgId, id), { projectId: projectId ?? null }],
    queryFn: async () => {
      // AIX-861: pass project_id so a single-project detail view masks a
      // non-contributor author the same way the project-scoped list does.
      const qs = projectId ? `?project_id=${encodeURIComponent(projectId)}` : "";
      const response = await api.get<{ data: ToolEvent }>(`/organizations/${orgId}/events/${id}${qs}`);
      return response.data;
    },
    enabled: !!orgId && !!id,
  });
}

export const EXPORT_FAILED_MESSAGE = "Export failed. Please try again.";

export interface ResumedEventExportHandlers {
  onQueued: () => void;
  onError: () => void;
  onSettled: () => void;
}

// Job ids being polled in this page session, so a resume never double-downloads a fresh export.
const activeEventExportJobs = new Set<string>();

async function trackQueuedEventExport(orgId: string, jobId: string, filename: string): Promise<void> {
  if (activeEventExportJobs.has(jobId)) return;
  activeEventExportJobs.add(jobId);
  addPendingEventExport(orgId, { jobId, filename });
  toast.loading("Preparing your export…", {
    id: jobId,
    description: "It will download automatically.",
    duration: Infinity,
  });
  try {
    await downloadQueuedEventExport(orgId, jobId, filename);
    removePendingEventExport(orgId, jobId);
    toast.success("Export downloaded", { id: jobId, description: filename, duration: 5000 });
  } catch (err) {
    toast.dismiss(jobId);
    // A timeout leaves the job resumable; failed/expired jobs cannot be retried.
    if (!(err instanceof EventExportTimeoutError)) removePendingEventExport(orgId, jobId);
    throw err;
  } finally {
    activeEventExportJobs.delete(jobId);
  }
}

export function useExportEvents(orgId: string, resumeHandlers?: ResumedEventExportHandlers) {
  const [isExporting, setIsExporting] = useState(false);
  const handlersRef = useRef(resumeHandlers);
  handlersRef.current = resumeHandlers;

  // Resume exports that were queued before a reload / tab close.
  useEffect(() => {
    if (!orgId) return;
    getPendingEventExports(orgId)
      .filter((e) => !activeEventExportJobs.has(e.jobId))
      .forEach(({ jobId, filename }) => {
        handlersRef.current?.onQueued();
        trackQueuedEventExport(orgId, jobId, filename)
          .catch(() => handlersRef.current?.onError())
          .finally(() => handlersRef.current?.onSettled());
      });
  }, [orgId]);

  const exportEvents = useCallback(
    async (params: EventsParams & { filename: string }, options?: { onQueued?: () => void }) => {
      if (!orgId) return;
      setIsExporting(true);
      try {
        const { filename, ...filterParams } = params;
        const searchParams = new URLSearchParams();
        Object.entries(filterParams).forEach(([k, v]) => {
          appendQueryParam(searchParams, k, v);
        });
        const query = searchParams.toString();
        const endpoint = `/organizations/${orgId}/events/export${query ? `?${query}` : ""}`;
        const result = await downloadBlob(endpoint, filename, "text/csv", orgId);
        if (result.queued && result.jobId) {
          options?.onQueued?.();
          await trackQueuedEventExport(orgId, result.jobId, filename);
        }
        return result;
      } finally {
        setIsExporting(false);
      }
    },
    [orgId]
  );

  return { exportEvents, isExporting };
}

export function useEventAuditTrail(orgId: string, id: string) {
  return useQuery({
    queryKey: queryKeys.events.auditTrail(orgId, id),
    queryFn: () => api.get<EventAuditEntry[]>(`/organizations/${orgId}/events/${id}/audit_trail`),
    enabled: !!orgId && !!id,
  });
}

export interface EventsSummary {
  totalEvents: number;
  totalTokensIn: number;
  totalTokensOut: number;
  totalCostUsd: number;
  byTool: Record<string, number>;
  byEventType: Record<string, number>;
  byUser: Record<string, number>;
  timeRange: { start: string | null; end: string | null };
  /** Server-side export row cap (EXPORT_MAX_ROWS). */
  exportMaxRows?: number;
}

export function useEventsSummary(orgId: string) {
  return useQuery({
    queryKey: queryKeys.events.summary(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: EventsSummary }>(`/organizations/${orgId}/events/summary`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export interface PaginationMeta {
  current_page: number;
  total_pages: number;
  total_count: number;
  per_page: number;
}

export interface UnattributedEventsParams {
  toolName?: string;
  startDate?: string;
  endDate?: string;
  minConfidence?: number;
  page?: number;
  per_page?: number;
}

export function useUnattributedEvents(
  orgId: string,
  params?: UnattributedEventsParams,
  options?: { enabled?: boolean }
) {
  const enabled = (options?.enabled ?? true) && !!orgId;
  return useQuery({
    queryKey: [...queryKeys.events.unattributed(orgId), params] as const,
    queryFn: async () => {
      const query = new URLSearchParams();
      if (params?.toolName) query.set("tool_name", params.toolName);
      if (params?.startDate) query.set("start_date", params.startDate);
      if (params?.endDate) query.set("end_date", params.endDate);
      if (params?.minConfidence != null) query.set("min_confidence", String(params.minConfidence));
      if (params?.page != null) query.set("page", String(params.page));
      if (params?.per_page != null) query.set("per_page", String(params.per_page));
      const qs = query.toString();
      const payload = await api.get<{ data: ToolEvent[]; meta: PaginationMeta }>(
        `/organizations/${orgId}/events/unattributed${qs ? `?${qs}` : ""}`
      );
      return {
        data: payload.data ?? [],
        meta: payload.meta,
      };
    },
    enabled,
    staleTime: 30_000,
  });
}

export function useAttributeEvent(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ eventId, userId }: { eventId: string; userId: string }) =>
      api.post(`/organizations/${orgId}/events/${eventId}/attribute`, { user_id: userId }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unattributed(orgId) });
    },
  });
}

export function useBulkAttributeEvents(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ eventIds, userId }: { eventIds: string[]; userId: string }) =>
      api.post(`/organizations/${orgId}/events/attribute_bulk`, { event_ids: eventIds, user_id: userId }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unattributed(orgId) });
    },
  });
}

export function useEventsUnmappedActors(orgId: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.events.unmappedActors(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: EventsUnmappedActor[] }>(
        `/organizations/${orgId}/events/unmapped_actors`
      );
      return response.data;
    },
    enabled: (options?.enabled ?? true) && !!orgId,
  });
}

export function useEventsMapActor(orgId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({
      toolName,
      identifier,
      userId,
    }: {
      toolName: string;
      identifier: string;
      userId: string;
    }) =>
      api.post(`/organizations/${orgId}/events/map_actor`, {
        tool_name: toolName,
        identifier,
        user_id: userId,
      }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unmappedActors(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unattributed(orgId) });
    },
  });
}

const ATTRIBUTION_STATUS_POLL_MS = 5000;

export function useAttributionStatus(orgId: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.events.attributionStatus(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: AttributionRunStatus }>(
        `/organizations/${orgId}/events/attribution_status`
      );
      return response.data;
    },
    enabled: (options?.enabled ?? true) && !!orgId,
    refetchInterval: (query) =>
      query.state.data && query.state.data.status !== "idle" ? ATTRIBUTION_STATUS_POLL_MS : false,
  });
}

export function useRunAttribution(orgId: string) {
  const queryClient = useQueryClient();
  const statusKey = queryKeys.events.attributionStatus(orgId);

  return useMutation({
    mutationFn: async () => {
      const response = await api.post<{ data: AttributionRunStatus }>(
        `/organizations/${orgId}/events/run_attribution`
      );
      return response.data;
    },
    onSuccess: (status) => {
      queryClient.setQueryData(statusKey, status);
    },
    onError: (error) => {
      const refused = error instanceof ApiError ? (error.data as { data?: AttributionRunStatus } | null)?.data : undefined;
      if (refused) {
        queryClient.setQueryData(statusKey, refused);
      } else {
        queryClient.invalidateQueries({ queryKey: statusKey });
      }
    },
  });
}

// ============================================================================
// Stats Hooks
// ============================================================================

export function useOverviewStats(orgId: string, projectId?: string, period?: DashboardPeriod) {
  return useQuery({
    queryKey: queryKeys.stats.overview(orgId, projectId, period),
    queryFn: () => {
      const p = new URLSearchParams();
      if (projectId) p.set("project_id", projectId);
      if (period?.type === "all_time") {
        p.set("all_time", "true");
      } else if (period?.type === "month") {
        p.set("month", period.value);
      }
      const qs = p.toString();
      return api.get<OverviewStats>(appendTz(`/organizations/${orgId}/stats/overview${qs ? `?${qs}` : ""}`));
    },
    enabled: !!orgId,
    refetchInterval: 30000,
  });
}

// Active users over a rolling window (default 7 days), decoupled from the dashboard
// month filter. Honours the optional project scope.
export function useActiveUsers(orgId: string, projectId?: string, days = 7) {
  return useQuery({
    queryKey: queryKeys.stats.activeUsers(orgId, projectId, days),
    queryFn: () => {
      const p = new URLSearchParams();
      p.set("days", String(days));
      if (projectId) p.set("project_id", projectId);
      return api.get<ActiveUsersResponse>(appendTz(`/organizations/${orgId}/stats/active_users?${p.toString()}`));
    },
    enabled: !!orgId,
    staleTime: 5 * 60 * 1000,
    refetchInterval: 5 * 60 * 1000,
  });
}

export function useDailyStats(
  orgId: string,
  period?: DashboardPeriod,
  days = 30,
  granularity?: "day" | "week" | "month",
  projectId?: string
) {
  const allTime = period?.type === "all_time";
  const month = period?.type === "month" ? period.value : undefined;

  return useQuery({
    queryKey: queryKeys.stats.daily(orgId, period, days, granularity, projectId),
    queryFn: () => {
      const p = new URLSearchParams();
      if (allTime) {
        p.set("all_time", "true");
        p.set("period", granularity ?? "month");
      } else if (month) {
        p.set("month", month);
      } else {
        p.set("days", String(days));
      }
      if (projectId) p.set("project_id", projectId);
      return api.get<{ data: DailyStats[]; tool_breakdown: ToolUsageStats[] }>(
        appendTz(`/organizations/${orgId}/stats/daily?${p}`)
      );
    },
    enabled: !!orgId,
  });
}

export function useHourlyStats(orgId: string, hours = 24) {
  return useQuery({
    queryKey: queryKeys.stats.hourly(orgId, hours),
    queryFn: () => api.get<HourlyStats[]>(`/organizations/${orgId}/stats/hourly?hours=${hours}`),
    enabled: !!orgId,
  });
}

interface ActivityHeatmapData {
  date: string;
  count: number;
}

export function useActivityHeatmap(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "stats", "heatmap", getDashboardTimezone()],
    queryFn: () => api.get<ActivityHeatmapData[]>(appendTz(`/organizations/${orgId}/stats/heatmap`)),
    enabled: !!orgId,
  });
}

export interface DailyToolData {
  date: string;
  [toolName: string]: string | number;
}

export interface DailyByToolResponse {
  data: DailyToolData[];
  tools: string[];
  granularity: "day" | "month";
  period?: "day" | "week" | "month";
}

export interface DailyByToolOpts {
  days?: number;
  period?: "day" | "week" | "month";
  month?: string;
  projectId?: string;
  allTime?: boolean;
  enabled?: boolean;
}

export function useDailyByTool(orgId: string, opts: DailyByToolOpts | number = {}) {
  const normalized: DailyByToolOpts = typeof opts === "number" ? { days: opts } : opts;
  const { days = 30, period, month, projectId, allTime, enabled = true } = normalized;

  return useQuery({
    queryKey: ["organizations", orgId, "stats", "daily_by_tool", normalized, getDashboardTimezone()],
    queryFn: () => {
      const p = new URLSearchParams();
      if (allTime) {
        p.set("all_time", "true");
        if (period) p.set("period", period);
      } else {
        if (!month) p.set("days", String(days));
        if (period) p.set("period", period);
        if (month) p.set("month", month);
      }
      if (projectId) p.set("project_id", projectId);
      return api.get<DailyByToolResponse>(appendTz(`/organizations/${orgId}/stats/daily_by_tool?${p}`));
    },
    enabled: !!orgId && enabled,
  });
}

function memberUsageParams({ days = 30, period, month, projectId, allTime }: DailyByToolOpts): URLSearchParams {
  const p = new URLSearchParams();
  if (allTime) {
    p.set("all_time", "true");
    if (period) p.set("period", period);
  } else {
    if (!month) p.set("days", String(days));
    if (period) p.set("period", period);
    if (month) p.set("month", month);
  }
  if (projectId) p.set("project_id", projectId);
  return p;
}

// Per-member variant of useDailyByTool (spec §3.4): usage-by-tool scoped to one member's
// events, hitting the members/:id/stats/daily_by_tool path. Same response shape and options.
export function useMemberDailyByTool(
  orgId: string,
  userId: string,
  opts: DailyByToolOpts | number = {},
) {
  const normalized: DailyByToolOpts = typeof opts === "number" ? { days: opts } : opts;
  const { enabled = true } = normalized;

  return useQuery({
    queryKey: queryKeys.members.dailyByTool(orgId, userId, normalized),
    queryFn: () =>
      api.get<DailyByToolResponse>(
        appendTz(`/organizations/${orgId}/members/${userId}/stats/daily_by_tool?${memberUsageParams(normalized)}`),
      ),
    enabled: !!orgId && !!userId && enabled,
  });
}

// Per-member variant of useDailyByModel: the Model side of the member dashboard's
// Tool | Model toggle (members/:id/stats/daily_by_model). Same options as the tool hook.
export function useMemberDailyByModel(orgId: string, userId: string, opts: DailyByToolOpts = {}) {
  const { enabled = true } = opts;

  return useQuery({
    queryKey: queryKeys.members.dailyByModel(orgId, userId, opts),
    queryFn: () =>
      api.get<DailyByModelResponse>(
        appendTz(`/organizations/${orgId}/members/${userId}/stats/daily_by_model?${memberUsageParams(opts)}`),
      ),
    enabled: !!orgId && !!userId && enabled,
  });
}

export interface RiskAlertRow {
  toolName: string;
  // "aixle_flow" rows are Aixle Flow events for the tool, listed apart from its native row.
  source?: "native" | "aixle_flow";
  eventCount: number;
  tokensIn: number;
  tokensOut: number;
  costUsd: number;
  // Enriched for the Insights risk table (AIX-719). Older callers still read eventCount
  // (== alertCount). totalEvents/scanned/promptContent are optional for backward compat.
  totalEvents?: number;
  scanned?: number;
  alertCount?: number;
  promptContent?: "captured" | "none" | "off" | "not_collected";
}

export function useOrgRiskAlerts(orgId: string, projectId?: string, period?: DashboardPeriod, userId?: string) {
  return useQuery({
    queryKey: queryKeys.stats.riskAlerts(orgId, projectId, period, userId),
    queryFn: () => {
      const p = new URLSearchParams();
      if (projectId) p.set("project_id", projectId);
      if (userId) p.set("user_id", userId);
      if (period?.type === "all_time") {
        p.set("all_time", "true");
      } else if (period?.type === "month") {
        p.set("month", period.value);
      }
      const qs = p.toString();
      return api.get<RiskAlertRow[]>(appendTz(`/organizations/${orgId}/stats/risk_alerts${qs ? `?${qs}` : ""}`));
    },
    enabled: !!orgId,
    staleTime: 60_000,
  });
}

export interface DailyModelData {
  date: string;
  [modelName: string]: string | number;
}

export interface DailyByModelResponse {
  data: DailyModelData[];
  models: string[];
}

export function useDailyByModel(orgId: string, opts: DailyByToolOpts | number = {}) {
  const normalized: DailyByToolOpts = typeof opts === "number" ? { days: opts } : opts;
  const { days = 30, period, month, projectId, allTime, enabled = true } = normalized;

  return useQuery({
    queryKey: queryKeys.stats.dailyByModel(orgId, normalized),
    queryFn: () => {
      const p = new URLSearchParams();
      if (allTime) {
        p.set("all_time", "true");
        if (period) p.set("period", period);
      } else {
        if (!month) p.set("days", String(days));
        if (period) p.set("period", period);
        if (month) p.set("month", month);
      }
      if (projectId) p.set("project_id", projectId);
      return api.get<DailyByModelResponse>(appendTz(`/organizations/${orgId}/stats/daily_by_model?${p}`));
    },
    enabled: !!orgId && enabled,
  });
}

// ============================================================================
// Tool Analytics Hooks (shared by Cursor & OpenRouter pages)
// ============================================================================

export interface ActiveToolStat {
  tool_name: string;
  total_events: number;
  total_cost_usd: number;
  active_users: number;
}

export function useActiveTools(orgId: string) {
  return useQuery({
    queryKey: queryKeys.stats.activeTools(orgId),
    queryFn: () =>
      api.get<{ tools: ActiveToolStat[] }>(
        appendTz(`/organizations/${orgId}/stats/active_tools`)
      ),
    enabled: !!orgId,
    refetchInterval: 30000,
  });
}

// ============================================================================
// Unified Billing Hooks (AIX-719)
// Read-only spend aggregations over billing_line_items. Optional start/end are
// ISO 8601 dates (YYYY-MM-DD); the API defaults to the last 30 days when omitted.
// ============================================================================

function billingQuery(start?: string, end?: string, opts?: { projectId?: string; provider?: string }): string {
  const p = new URLSearchParams();
  if (start) p.set("start_date", start);
  if (end) p.set("end_date", end);
  if (opts?.projectId) p.set("project_id", opts.projectId);
  if (opts?.provider) p.set("provider", opts.provider);
  const qs = p.toString();
  return qs ? `?${qs}` : "";
}

// Activity-tab overlay filter: scope the cost×commit series to a single project or user
// (mutually exclusive). Undefined → org-wide.
export type BillingActivityFilter =
  | { type: "project"; id: string }
  | { type: "user"; id: string }
  | undefined;

function activityQuery(filter: BillingActivityFilter, start?: string, end?: string, provider?: string): string {
  const p = new URLSearchParams();
  if (start) p.set("start_date", start);
  if (end) p.set("end_date", end);
  if (filter?.type === "project") p.set("project_id", filter.id);
  if (filter?.type === "user") p.set("user_id", filter.id);
  if (provider) p.set("provider", provider);
  const qs = p.toString();
  return qs ? `?${qs}` : "";
}

export function useBillingSummary(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.summary(orgId, start, end, projectId, provider),
    queryFn: () => {
      const p = new URLSearchParams();
      if (start) p.set("start_date", start);
      if (end) p.set("end_date", end);
      if (projectId) p.set("project_id", projectId);
      if (provider) p.set("provider", provider);
      const qs = p.toString();
      return api.get<BillingSummary>(`/organizations/${orgId}/billing/summary${qs ? `?${qs}` : ""}`);
    },
    enabled: !!orgId,
  });
}

export function useBillingByProvider(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.byProvider(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: BillingProviderSlice[] }>(
        `/organizations/${orgId}/billing/by_provider${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

// Monthly tokens per provider for the Team-tab Usage Breakdown (Provider mode). The "No project"
// filter value (`__none__`) is sent as `none`, which is what the endpoint expects.
export function useTokensByProvider(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.stats.tokensByProvider(orgId, start, end, projectId, provider),
    queryFn: () => {
      const p = new URLSearchParams();
      if (start) p.set("start_date", start);
      if (end) p.set("end_date", end);
      if (projectId) p.set("project_id", projectId === "__none__" ? "none" : projectId);
      if (provider) p.set("provider", provider);
      return api.get<TokensByProviderResponse>(
        appendTz(`/organizations/${orgId}/stats/tokens_by_provider?${p}`),
      );
    },
    enabled: !!orgId,
  });
}

export interface CoverageByConnector {
  organization_connector_id: string | null;
  provider: string | null;
  label: string | null;
  unlinked: boolean;
  cost_usd: number;
  unattributed_cost_usd: number;
  coverage_ratio: number | null;
}

export function useBillingCoverageByConnector(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.coverageByConnector(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: CoverageByConnector[] }>(
        `/organizations/${orgId}/billing/coverage_by_connector${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

export function useBillingByModel(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.byModel(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: BillingModelSlice[] }>(
        `/organizations/${orgId}/billing/by_model${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

export function useBillingByUser(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.byUser(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: BillingUserSlice[] }>(
        `/organizations/${orgId}/billing/by_user${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

export function useBillingTrend(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.trend(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: BillingTrendPoint[]; as_of?: string | null }>(
        `/organizations/${orgId}/billing/trend${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

export function useBillingByProject(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.byProject(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<{ data: BillingProjectSlice[] }>(
        `/organizations/${orgId}/billing/by_project${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

export function useCommitsByProject(orgId: string, start?: string, end?: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.billing.commitsByProject(orgId, start, end),
    queryFn: () =>
      api.get<CommitsByProject>(
        `/organizations/${orgId}/billing/commits_by_project${billingQuery(start, end)}`
      ),
    enabled: !!orgId && (options?.enabled ?? true),
  });
}

export function useCommitsByUser(orgId: string, start?: string, end?: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.billing.commitsByUser(orgId, start, end),
    queryFn: () =>
      api.get<CommitsByUser>(
        `/organizations/${orgId}/billing/commits_by_user${billingQuery(start, end)}`
      ),
    enabled: !!orgId && (options?.enabled ?? true),
  });
}

export function usePrsByProject(orgId: string, start?: string, end?: string) {
  return useQuery({
    queryKey: queryKeys.billing.prsByProject(orgId, start, end),
    queryFn: () =>
      api.get<PrsByProject>(
        `/organizations/${orgId}/billing/prs_by_project${billingQuery(start, end)}`
      ),
    enabled: !!orgId,
  });
}

export function usePrsByUser(orgId: string, start?: string, end?: string) {
  return useQuery({
    queryKey: queryKeys.billing.prsByUser(orgId, start, end),
    queryFn: () =>
      api.get<PrsByUser>(
        `/organizations/${orgId}/billing/prs_by_user${billingQuery(start, end)}`
      ),
    enabled: !!orgId,
  });
}

export function useLinesByProject(orgId: string, start?: string, end?: string) {
  return useQuery({
    queryKey: queryKeys.billing.linesByProject(orgId, start, end),
    queryFn: () =>
      api.get<LinesByProject>(
        `/organizations/${orgId}/billing/lines_by_project${billingQuery(start, end)}`
      ),
    enabled: !!orgId,
  });
}

export function useLinesByUser(orgId: string, start?: string, end?: string) {
  return useQuery({
    queryKey: queryKeys.billing.linesByUser(orgId, start, end),
    queryFn: () =>
      api.get<LinesByUser>(
        `/organizations/${orgId}/billing/lines_by_user${billingQuery(start, end)}`
      ),
    enabled: !!orgId,
  });
}

export function useFeaturesByProject(
  orgId: string,
  projectId: string,
  start?: string,
  end?: string
) {
  return useQuery({
    queryKey: queryKeys.billing.featuresByProject(orgId, projectId, start, end),
    queryFn: () =>
      api.get<FeaturesByProject>(
        `/organizations/${orgId}/billing/features_by_project${billingQuery(start, end, { projectId })}`
      ),
    enabled: !!orgId && !!projectId,
  });
}

export function useCostCommitSeries(
  orgId: string,
  filter?: BillingActivityFilter,
  start?: string,
  end?: string,
  provider?: string
) {
  return useQuery({
    queryKey: queryKeys.billing.costCommitSeries(orgId, filter, start, end, provider),
    queryFn: () =>
      api.get<CostCommitSeries>(
        `/organizations/${orgId}/billing/cost_commit_series${activityQuery(filter, start, end, provider)}`
      ),
    enabled: !!orgId,
  });
}

export function useBillingHealth(orgId: string, start?: string, end?: string, projectId?: string, provider?: string) {
  return useQuery({
    queryKey: queryKeys.billing.health(orgId, start, end, projectId, provider),
    queryFn: () =>
      api.get<BillingHealth>(
        `/organizations/${orgId}/billing/health${billingQuery(start, end, { projectId, provider })}`
      ),
    enabled: !!orgId,
  });
}

// Per-user billing detail (spend, budget, breakdown) for the Member dashboard.
export function useBillingUserDetail(
  orgId: string,
  userId: string,
  start?: string,
  end?: string,
  projectId?: string
) {
  return useQuery({
    queryKey: queryKeys.billing.userDetail(orgId, userId, start, end, projectId),
    queryFn: () =>
      api.get<BillingUserDetail>(
        `/organizations/${orgId}/billing/users/${userId}${billingQuery(start, end, { projectId })}`
      ),
    enabled: !!orgId && !!userId,
  });
}

export function useToolOverview(orgId: string, tool: string) {
  return useQuery({
    queryKey: queryKeys.stats.toolOverview(orgId, tool),
    queryFn: () =>
      api.get<ToolOverviewStats>(appendTz(`/organizations/${orgId}/stats/tools/${tool}/overview`)),
    enabled: !!orgId && !!tool,
    refetchInterval: 30000,
  });
}

export function useToolModels(orgId: string, tool: string, days = 30, projectId?: string) {
  return useQuery({
    queryKey: queryKeys.stats.toolModels(orgId, tool, days, projectId),
    queryFn: () => {
      const p = new URLSearchParams({ days: String(days) });
      if (projectId) p.set("project_id", projectId);
      return api.get<ToolModelsResponse>(appendTz(`/organizations/${orgId}/stats/tools/${tool}/models?${p}`));
    },
    enabled: !!orgId && !!tool,
  });
}

export function useToolUsers(orgId: string, tool: string, days = 30, projectId?: string) {
  return useQuery({
    queryKey: queryKeys.stats.toolUsers(orgId, tool, days, projectId),
    queryFn: () => {
      const p = new URLSearchParams({ days: String(days) });
      if (projectId) p.set("project_id", projectId);
      return api.get<ToolUsersResponse>(appendTz(`/organizations/${orgId}/stats/tools/${tool}/users?${p}`));
    },
    enabled: !!orgId && !!tool,
  });
}

export function useToolDaily(orgId: string, tool: string, days = 30, period?: "day" | "week" | "month", projectId?: string) {
  return useQuery({
    queryKey: queryKeys.stats.toolDaily(orgId, tool, days, period, projectId),
    queryFn: () => {
      const p = new URLSearchParams({ days: String(days) });
      if (period) p.set("period", period);
      if (projectId) p.set("project_id", projectId);
      return api.get<ToolDailyResponse>(appendTz(`/organizations/${orgId}/stats/tools/${tool}/daily?${p}`));
    },
    enabled: !!orgId && !!tool,
  });
}

export function useToolEventTypes(orgId: string, tool: string, days = 30, projectId?: string) {
  return useQuery({
    queryKey: queryKeys.stats.toolEventTypes(orgId, tool, days, projectId),
    queryFn: () => {
      const p = new URLSearchParams({ days: String(days) });
      if (projectId) p.set("project_id", projectId);
      return api.get<ToolEventTypesResponse>(appendTz(`/organizations/${orgId}/stats/tools/${tool}/event_types?${p}`));
    },
    enabled: !!orgId && !!tool,
  });
}

export function useConnectorSyncStatus(orgId: string, connectorId: string, options?: { enabled?: boolean }) {
  return useQuery({
    queryKey: queryKeys.connectors.syncStatus(orgId, connectorId),
    queryFn: () =>
      api.get<ConnectorSyncStatus>(
        `/organizations/${orgId}/connectors/${connectorId}/sync_status`
      ),
    enabled: !!orgId && !!connectorId && (options?.enabled ?? true),
  });
}

// ============================================================================
// Alerts Hooks (if implemented)
// ============================================================================

export function useAlerts(orgId: string) {
  return useQuery({
    queryKey: queryKeys.alerts.all(orgId),
    queryFn: () => api.get<Alert[]>(`/organizations/${orgId}/alerts`),
    enabled: !!orgId,
  });
}

// ============================================================================
// Invitation Hooks
// ============================================================================

export function useInvitations(orgId: string, status?: string) {
  return useQuery({
    queryKey: queryKeys.invitations.all(orgId),
    queryFn: async () => {
      const params = status ? `?status=${status}` : "";
      const response = await api.get<{ data: Invitation[] }>(`/organizations/${orgId}/invitations${params}`);
      return response.data;
    },
    enabled: !!orgId,
  });
}

export function useCreateInvitation() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, email, role }: { orgId: string; email: string; role: MemberRole }) =>
      api.post<{ data: Invitation }>(`/organizations/${orgId}/invitations`, { email, role }),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.invitations.all(orgId) });
    },
  });
}

export function useRevokeInvitation() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, invitationId }: { orgId: string; invitationId: string }) =>
      api.delete(`/organizations/${orgId}/invitations/${invitationId}`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.invitations.all(orgId) });
    },
  });
}

export function useResendInvitation() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: ({ orgId, invitationId }: { orgId: string; invitationId: string }) =>
      api.post<{ data: Invitation }>(`/organizations/${orgId}/invitations/${invitationId}/resend`),
    onSuccess: (_, { orgId }) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.invitations.all(orgId) });
    },
  });
}

// Public invitation endpoints (for viewing and accepting invitations)
export function useInvitationByToken(token: string) {
  return useQuery({
    queryKey: queryKeys.invitations.byToken(token),
    queryFn: async () => {
      const response = await api.get<{ data: InvitationPublic }>(`/invitations/${token}`, { skipAuth: true });
      return response.data;
    },
    enabled: !!token,
    retry: false, // Don't retry on 404
  });
}

export function useAcceptInvitation() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (token: string) =>
      api.post<{ message: string; data: { organization: { id: string; name: string; slug: string }; role: string } }>(
        `/invitations/${token}/accept`
      ),
    onSuccess: (_data, token) => {
      queryClient.invalidateQueries({ queryKey: queryKeys.user.organizations });
      queryClient.invalidateQueries({ queryKey: queryKeys.invitations.check });
      queryClient.invalidateQueries({ queryKey: queryKeys.invitations.byToken(token) });
    },
  });
}

export function useCheckPendingInvitations() {
  return useQuery({
    queryKey: queryKeys.invitations.check,
    queryFn: async () => {
      const response = await api.get<{ data: InvitationPublic[] }>("/invitations/check");
      return response.data;
    },
  });
}

// ============================================================================
// Audit Log Hooks
// ============================================================================

export interface AuditLogFilters {
  page?: number;
  per_page?: number;
  actor_id?: string;
  log_action?: string;
  resource_type?: string;
  from_date?: string;
  to_date?: string;
}

export interface UnifiedAuditLogFilters {
  page?: number;
  per_page?: number;
  scope?: "organization" | "project" | "admin";
  severity?: "info" | "warning" | "critical";
  outcome?: "success" | "failure";
  from_date?: string;
  to_date?: string;
  actor_id?: string;
}

export function useOrganizationAuditLogs(orgId: string, filters: AuditLogFilters = {}) {
  return useQuery({
    queryKey: queryKeys.auditLogs.all(orgId, filters as Record<string, unknown>),
    queryFn: async () => {
      const params = new URLSearchParams();
      if (filters.page) params.set("page", String(filters.page));
      if (filters.per_page) params.set("per_page", String(filters.per_page));
      if (filters.actor_id) params.set("actor_id", filters.actor_id);
      if (filters.log_action) params.set("log_action", filters.log_action);
      if (filters.resource_type) params.set("resource_type", filters.resource_type);
      if (filters.from_date) params.set("from_date", filters.from_date);
      if (filters.to_date) params.set("to_date", filters.to_date);
      const query = params.toString();
      return api.get<PaginatedResponse<OrganizationAuditLog>>(
        `/organizations/${orgId}/audit_logs${query ? `?${query}` : ""}`
      );
    },
    enabled: !!orgId,
  });
}

export function useProjectAuditLogs(projectId: string, filters: AuditLogFilters = {}) {
  return useQuery({
    queryKey: queryKeys.projectAuditLogs.all(projectId, filters as Record<string, unknown>),
    queryFn: async () => {
      const params = new URLSearchParams();
      if (filters.page) params.set("page", String(filters.page));
      if (filters.per_page) params.set("per_page", String(filters.per_page));
      if (filters.actor_id) params.set("actor_id", filters.actor_id);
      if (filters.log_action) params.set("log_action", filters.log_action);
      if (filters.resource_type) params.set("resource_type", filters.resource_type);
      if (filters.from_date) params.set("from_date", filters.from_date);
      if (filters.to_date) params.set("to_date", filters.to_date);
      const query = params.toString();
      return api.get<PaginatedResponse<ProjectAuditLog>>(
        `/projects/${projectId}/audit_logs${query ? `?${query}` : ""}`
      );
    },
    enabled: !!projectId,
  });
}

export function useUnifiedAuditLogs(orgId: string, filters: UnifiedAuditLogFilters = {}) {
  return useQuery({
    queryKey: queryKeys.unifiedAuditLogs.all(orgId, filters as Record<string, unknown>),
    queryFn: async () => {
      const params = new URLSearchParams();
      if (filters.page) params.set("page", String(filters.page));
      if (filters.per_page) params.set("per_page", String(filters.per_page));
      if (filters.scope) params.set("scope", filters.scope);
      if (filters.severity) params.set("severity", filters.severity);
      if (filters.outcome) params.set("outcome", filters.outcome);
      if (filters.from_date) params.set("from_date", filters.from_date);
      if (filters.to_date) params.set("to_date", filters.to_date);
      if (filters.actor_id) params.set("actor_id", filters.actor_id);
      const query = params.toString();
      return api.get<{ data: UnifiedAuditLog[]; meta: UnifiedPaginatedMeta }>(
        `/organizations/${orgId}/audit_logs/unified${query ? `?${query}` : ""}`
      );
    },
    enabled: !!orgId,
  });
}

export function useExportUnifiedAuditLogs(orgId: string) {
  const [isExporting, setIsExporting] = useState(false);

  const exportLogs = useCallback(
    async (filters: Omit<UnifiedAuditLogFilters, "page" | "per_page">) => {
      if (!orgId) return;
      setIsExporting(true);
      try {
        const searchParams = new URLSearchParams();
        Object.entries(filters).forEach(([k, v]) => {
          if (v !== undefined && v !== null && v !== "") searchParams.append(k, String(v));
        });
        const query = searchParams.toString();
        const endpoint = `/organizations/${orgId}/audit_logs/unified/export${query ? `?${query}` : ""}`;
        const filename = `audit_log_${new Date().toISOString().slice(0, 10)}.csv`;
        return await downloadBlob(endpoint, filename, "text/csv", orgId);
      } finally {
        setIsExporting(false);
      }
    },
    [orgId]
  );

  return { exportLogs, isExporting };
}

// ============================================================================
// Issue Provider Hooks
// ============================================================================

export interface IssueFilters {
  status_category?: string;
  type?: string;
  assignee?: string;
  page?: number;
  per_page?: number;
}

export function useProjectIssues(projectId: string, filters?: IssueFilters) {
  return useQuery({
    queryKey: queryKeys.issues.all(projectId, filters as Record<string, unknown>),
    queryFn: async () => {
      const params = new URLSearchParams();
      if (filters?.status_category) params.set("status_category", filters.status_category);
      if (filters?.type) params.set("type", filters.type);
      if (filters?.assignee) params.set("assignee", filters.assignee);
      if (filters?.page) params.set("page", String(filters.page));
      if (filters?.per_page) params.set("per_page", String(filters.per_page));
      const query = params.toString();
      return api.get<PaginatedResponse<Issue>>(
        `/projects/${projectId}/issues${query ? `?${query}` : ""}`
      );
    },
    enabled: !!projectId,
  });
}

// GET /api/v1/organizations/:orgId/connectors/:connectorId/available_projects
export function useAvailableJiraProjects(orgId: string, connectorId: string) {
  return useQuery({
    queryKey: queryKeys.connectors.availableProjects(orgId, connectorId),
    queryFn: async () => {
      const response = await api.get<{ data: JiraProject[] }>(
        `/organizations/${orgId}/connectors/${connectorId}/available_projects`
      );
      return response.data;
    },
    enabled: !!orgId && !!connectorId,
  });
}

export function useAvailableLinearProjects(orgId: string, connectorId: string) {
  return useQuery({
    queryKey: queryKeys.connectors.availableProjects(orgId, connectorId),
    queryFn: async () => {
      const response = await api.get<{ data: IssueProviderProject[] }>(
        `/organizations/${orgId}/connectors/${connectorId}/available_projects`
      );
      return response.data;
    },
    enabled: !!orgId && !!connectorId,
  });
}

// POST /api/v1/projects/:projectId/sync_issues
// Runs synchronously — only invalidate after the server confirms completion.
export function useSyncProjectIssues(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: () => api.post(`/projects/${projectId}/sync_issues`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "issues"] });
    },
  });
}

// POST /api/v1/projects/:projectId/link_jira
export function useLinkJira(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (payload: { connector_id: string; jira_project_key: string }) =>
      api.post<{ data: { linked: boolean } }>(`/projects/${projectId}/link_jira`, payload),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.detail(projectId) });
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "issues"] });
    },
  });
}

export function useLinkLinear(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: (payload: { connector_id: string; linear_project_id: string; linear_project_name: string }) =>
      api.post<{ data: { linked: boolean } }>(`/projects/${projectId}/link_linear`, payload),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.detail(projectId) });
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "issues"] });
    },
  });
}

export function useUnlinkIssues(projectId: string) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: () =>
      api.delete<{ data: { unlinked: boolean } }>(`/projects/${projectId}/unlink_issues`),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: queryKeys.projects.detail(projectId) });
      queryClient.invalidateQueries({ queryKey: ["projects", projectId, "issues"] });
    },
  });
}

// Model Pricing
export function useModelPricing(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "model_pricing"],
    queryFn: () => api.get<ModelPricingResponse>(`/organizations/${orgId}/model_pricing`),
    enabled: !!orgId,
  });
}

// Model Pricing Overrides
export function useModelPricingOverrides(orgId: string) {
  return useQuery({
    queryKey: ["organizations", orgId, "model_pricing_overrides"],
    queryFn: () =>
      api.get<ModelPricingOverridesResponse>(`/organizations/${orgId}/model_pricing/overrides`),
    enabled: !!orgId,
  });
}

function toOverridePayload(input: ModelPricingOverrideInput) {
  return {
    model_pattern: input.modelPattern,
    input_per_mtok: input.inputPerMtok,
    output_per_mtok: input.outputPerMtok,
  };
}

export function useCreateModelPricingOverride(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (input: ModelPricingOverrideInput) =>
      api.post<{ data: ModelPricingOverride }>(
        `/organizations/${orgId}/model_pricing/overrides`,
        toOverridePayload(input),
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "model_pricing_overrides"],
      });
    },
  });
}

export function useUpdateModelPricingOverride(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ id, ...input }: ModelPricingOverrideInput & { id: string }) =>
      api.put<{ data: ModelPricingOverride }>(
        `/organizations/${orgId}/model_pricing/overrides/${id}`,
        toOverridePayload(input),
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "model_pricing_overrides"],
      });
    },
  });
}

// AIX-206 ticket naming aliases
export { useRetentionPolicy as useOrgPolicy, useUpdateRetentionPolicy as useUpdateOrgPolicy };
export { useProjectMembers as useProjectMemberships };

export function useDeleteModelPricingOverride(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      api.delete(`/organizations/${orgId}/model_pricing/overrides/${id}`),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "model_pricing_overrides"],
      });
    },
  });
}

// ─── Organization Provider Settings (AIX-121) ──────────────────────────────

export interface OrgProviderSetting {
  id: string;
  provider: IntegrationProvider;
  enabled: boolean;
}

interface OrgProviderSettingsResponse {
  data: OrgProviderSetting[];
}

export function useOrgProviderSettings(orgId: string) {
  const { data, isLoading, isError } = useQuery({
    queryKey: ["organizations", orgId, "organization_provider_settings"],
    queryFn: () =>
      api.get<OrgProviderSettingsResponse>(
        `/organizations/${orgId}/organization_provider_settings`
      ),
    enabled: !!orgId,
    staleTime: 5 * 60 * 1000,
  });

  const enabledMap: Partial<Record<IntegrationProvider, boolean>> = useMemo(() => {
    if (!data?.data) return {};
    return Object.fromEntries(data.data.map((s) => [s.provider, s.enabled]));
  }, [data]);

  return { data: data?.data, enabledMap, isLoading, isError };
}

export function useUpdateOrgProviderSetting(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ provider, enabled }: { provider: IntegrationProvider; enabled: boolean }) =>
      api.patch<{ data: OrgProviderSetting }>(
        `/organizations/${orgId}/organization_provider_settings/${provider}`,
        { organization_provider_setting: { enabled } }
      ),
    onMutate: async ({ provider, enabled }) => {
      const queryKey = ["organizations", orgId, "organization_provider_settings"];
      await queryClient.cancelQueries({ queryKey });
      const previous = queryClient.getQueryData<OrgProviderSettingsResponse>(queryKey);
      if (previous) {
        queryClient.setQueryData<OrgProviderSettingsResponse>(queryKey, {
          ...previous,
          data: previous.data.some((s) => s.provider === provider)
            ? previous.data.map((s) => (s.provider === provider ? { ...s, enabled } : s))
            : [...previous.data, { id: `optimistic-${provider}`, provider, enabled }],
        });
      }
      return { previous };
    },
    onError: (_err, _vars, context) => {
      if (context?.previous) {
        queryClient.setQueryData(
          ["organizations", orgId, "organization_provider_settings"],
          context.previous
        );
      }
    },
    onSettled: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "organization_provider_settings"],
      });
    },
  });
}

// ── Export Records ──────────────────────────────────────────────────────────

export function useExportRecords(orgId: string, page = 1) {
  return useQuery({
    queryKey: ["organizations", orgId, "export_records", page],
    queryFn: async () => {
      const params = new URLSearchParams({ page: String(page) });
      return api.get<PaginatedResponse<ExportRecord>>(
        `/organizations/${orgId}/export_records?${params}`
      );
    },
    enabled: !!orgId,
    placeholderData: (prev) => prev,
    // Poll every 3 seconds while any record is pending or generating
    refetchInterval: (query) => {
      const data = query.state.data as PaginatedResponse<ExportRecord> | undefined;
      if (!data?.data.length) return false;
      return data.data.some((r) => r.status === "pending" || r.status === "generating") ? 3_000 : false;
    },
  });
}

export function useCreateExportRecord(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (data: { report_type: ExportReportType; format?: ExportFormat; date_range?: ExportDateRange }) =>
      api.post<{ data: ExportRecord }>(
        `/organizations/${orgId}/export_records`,
        { export_record: data }
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "export_records"],
      });
    },
  });
}

// ── Scheduled Exports ───────────────────────────────────────────────────────

export function useScheduledExports(orgId: string, page = 1) {
  return useQuery({
    queryKey: ["organizations", orgId, "scheduled_exports", page],
    queryFn: async () => {
      const params = new URLSearchParams({ page: String(page) });
      return api.get<PaginatedResponse<ScheduledExport>>(
        `/organizations/${orgId}/scheduled_exports?${params}`
      );
    },
    enabled: !!orgId,
    placeholderData: (prev) => prev,
  });
}

export function useCreateScheduledExport(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      report_type: ExportReportType;
      format?: ExportFormat;
      frequency: ExportFrequency;
      day_of_week?: number | null;
      day_of_month?: number | null;
      group_by?: string | null;
      recipients: string[];
    }) =>
      api.post<{ data: ScheduledExport }>(
        `/organizations/${orgId}/scheduled_exports`,
        { scheduled_export: data }
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "scheduled_exports"],
      });
    },
  });
}

export function useUpdateScheduledExport(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({
      id,
      ...data
    }: {
      id: string;
      active?: boolean;
      recipients?: string[];
      frequency?: ExportFrequency;
      day_of_week?: number | null;
      day_of_month?: number | null;
    }) =>
      api.patch<{ data: ScheduledExport }>(
        `/organizations/${orgId}/scheduled_exports/${id}`,
        { scheduled_export: data }
      ),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "scheduled_exports"],
      });
    },
  });
}

export function useDeleteScheduledExport(orgId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      api.delete(`/organizations/${orgId}/scheduled_exports/${id}`),
    onSuccess: () => {
      queryClient.invalidateQueries({
        queryKey: ["organizations", orgId, "scheduled_exports"],
      });
    },
  });
}

// ─── Personal Export (AIX-226) ─────────────────────────────────────────────

export interface PersonalExportParams {
  reportType: PersonalReportType;
  format: PersonalExportFormat;
  from?: string;
  to?: string;
}

export function useDownloadPersonalExport() {
  const [isDownloading, setIsDownloading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const download = useCallback(async (params: PersonalExportParams) => {
    setIsDownloading(true);
    setError(null);
    try {
      const query = new URLSearchParams({
        report_type: params.reportType,
        format: params.format,
        ...(params.from ? { from: params.from } : {}),
        ...(params.to ? { to: params.to } : {}),
      });
      const filename = `db90-personal-${params.reportType}-${params.from ?? "all"}-${params.to ?? new Date().toISOString().slice(0, 10)}.${params.format}`;
      const accept = params.format === "csv" ? "text/csv" : "application/json";
      await downloadBlob(`/users/me/exports?${query}`, filename, accept, null);
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : "Download failed";
      setError(msg);
    } finally {
      setIsDownloading(false);
    }
  }, []);

  return { download, isDownloading, error };
}

/** Per-tool setup status for Profile → Tools. Polled so "Sending" ages out. */
export function useMyToolStatus(orgId: string, enabled = true) {
  return useQuery({
    queryKey: queryKeys.user.myToolStatus(orgId),
    queryFn: async () => {
      const response = await api.get<{ data: MyToolStatus[] }>("/users/me/tool_status", {
        headers: { "X-Organization-ID": orgId },
      });
      return response.data;
    },
    enabled: !!orgId && enabled,
    staleTime: 30_000,
    refetchInterval: 60_000,
  });
}
