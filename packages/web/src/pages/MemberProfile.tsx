import { useCallback, useEffect, useMemo, useState } from "react";
import { Link, useNavigate, useParams, useSearchParams } from "react-router-dom";
import {
  ArrowLeft,
  ShieldCheck,
  User,
  Eye,
  GitCommitHorizontal,
} from "lucide-react";
import { FolderBoltIcon } from "@/components/icons";
import { useOrg } from "@/contexts/OrgContext";
import { useMember, useMemberEvents, useMemberStats, useProject, useEvents } from "@/hooks/useApi";
import { ApiError } from "@/lib/api";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Avatar, AvatarFallback, AvatarImage } from "@/components/ui/avatar";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { EventsTable, EventDrawer, type EventRow } from "@/components/events";
import { type SortDirection } from "@/components/ui/sort-button";
import { ProviderLogo } from "@/components/icons/ProviderLogo";
import { cn, humanizeToolName, toEventRow } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import { formatTokens, formatCost, formatCount, formatMediumUsDate } from "@/lib/formatters";

type MemberRole = "owner" | "member" | "viewer";

const roleConfig: Record<MemberRole, { label: string; icon: typeof ShieldCheck; color: string; bg: string }> = {
  owner: { label: "Owner", icon: ShieldCheck, color: "text-violet-400", bg: "bg-violet-500/10" },
  member: { label: "Member", icon: User, color: "text-blue-400", bg: "bg-blue-500/10" },
  viewer: { label: "Viewer", icon: Eye, color: "text-slate-400", bg: "bg-slate-500/10" },
};

function getInitials(name?: string | null, email?: string): string {
  if (name) {
    return name
      .split(" ")
      .map((word) => word[0])
      .join("")
      .toUpperCase()
      .slice(0, 2);
  }
  return email?.slice(0, 2).toUpperCase() || "U";
}

type EventSortField = "created_at" | "tool_name" | "risk_level" | "cost_usd";

const riskOrder: Record<string, number> = {
  critical: 4,
  high: 3,
  medium: 2,
  low: 1,
  none: 0,
};

/** Folder-tab silhouette: top edge, 45° chamfer, lower shelf, then a closed right side. */
const PROJECT_CARD_CLIP =
  "[clip-path:polygon(0%_0%,calc(100%-4.5rem)_0%,calc(100%-3.75rem)_11px,100%_11px,100%_100%,0%_100%)]";

function ProfileSkeleton() {
  return (
    <div className="space-y-6">
      <div className="flex items-center gap-4">
        <Skeleton className="size-9 rounded-md" />
        <div className="flex items-center gap-4">
          <Skeleton className="size-16 rounded-full" />
          <div className="space-y-2">
            <Skeleton className="h-6 w-40" />
            <Skeleton className="h-4 w-56" />
          </div>
        </div>
      </div>
      <div className="grid gap-4 md:grid-cols-4">
        {Array.from({ length: 4 }).map((_, i) => (
          <Skeleton key={i} className="h-[120px]" />
        ))}
      </div>
      <Skeleton className="h-[400px]" />
    </div>
  );
}

export interface MemberProfileViewProps {
  memberId: string;
  /** When true, hides the standalone page header (back control, avatar, identity row) for use inside User Settings. */
  embedded?: boolean;
  /** When set, shows a project-scoped commit history section. */
  projectId?: string;
}

export function MemberProfileView({ memberId, embedded = false, projectId }: MemberProfileViewProps) {
  const { currentOrg } = useOrg();
  const navigate = useNavigate();

  // Recent Activity sorting state
  const [eventSortField, setEventSortField] = useState<EventSortField>("created_at");
  const [eventSortDirection, setEventSortDirection] = useState<SortDirection>("desc");

  // Project commits sorting state
  const [commitSortField, setCommitSortField] = useState<EventSortField>("created_at");
  const [commitSortDirection, setCommitSortDirection] = useState<SortDirection>("desc");

  // Usage section tab
  const [usageTab, setUsageTab] = useState<"tool" | "model">("tool");

  // Event detail drawer state
  const [selectedEventId, setSelectedEventId] = useState<string | null>(null);
  const [drawerOpen, setDrawerOpen] = useState(false);

  const handleEventClick = useCallback((eventId: string) => {
    setSelectedEventId(eventId);
    setDrawerOpen(true);
  }, []);

  const {
    data: member,
    isLoading: memberLoading,
    isError: memberError,
    error: memberQueryError,
  } = useMember(currentOrg?.id || "", memberId);

  // Org switch can leave a stale member id that 404s in the new org — send the user
  // to the members list. Keep other errors (network / 403 / 5xx) on the page.
  // Skip when embedded (e.g. User Settings) so a transient 404 doesn't yank navigation.
  useEffect(() => {
    if (
      !embedded &&
      !memberLoading &&
      memberError &&
      memberQueryError instanceof ApiError &&
      memberQueryError.status === 404
    ) {
      navigate(AppRoutes.members.root, { replace: true });
    }
  }, [embedded, memberLoading, memberError, memberQueryError, navigate]);
  const {
    data: statsData,
    isLoading: statsLoading,
    error: statsError,
  } = useMemberStats(currentOrg?.id || "", memberId, "all");
  // The stats endpoint uses the same policy rule as the profile's data (self / org owner /
  // super admin / project owner over the member), so a 403 means "not allowed to view".
  const forbidden = statsError instanceof ApiError && statsError.status === 403;
  const { data: eventsResponse, isLoading: eventsLoading } = useMemberEvents(
    currentOrg?.id || "",
    memberId,
    { per_page: 10 }
  );
  const [projectCommitsPage, setProjectCommitsPage] = useState(1);
  const [projectCommitsPageSize, setProjectCommitsPageSize] = useState(20);

  const { data: projectData } = useProject(projectId || "");
  const { data: projectCommitsResponse, isLoading: projectCommitsLoading } = useEvents(
    currentOrg?.id || "",
    { user_id: member?.user_id, project_id: projectId, event_type: "commit", per_page: projectCommitsPageSize, page: projectCommitsPage },
    { enabled: !!projectId && !!member?.user_id }
  );

  const events: EventRow[] = useMemo(
    () => eventsResponse?.data?.map(toEventRow) ?? [],
    [eventsResponse]
  );

  const projectCommits: EventRow[] = useMemo(
    () => projectCommitsResponse?.data?.map(toEventRow) ?? [],
    [projectCommitsResponse]
  );

  const sortedEvents: EventRow[] = useMemo(() => {
    return [...events].sort((a, b) => {
      let comparison = 0;
      switch (eventSortField) {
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
            (riskOrder[a.risk_level || "none"] ?? 0) -
            (riskOrder[b.risk_level || "none"] ?? 0);
          break;
        case "cost_usd":
          comparison = (a.cost_usd || 0) - (b.cost_usd || 0);
          break;
      }
      return eventSortDirection === "asc" ? comparison : -comparison;
    });
  }, [events, eventSortField, eventSortDirection]);

  const sortedProjectCommits: EventRow[] = useMemo(() => {
    return [...projectCommits].sort((a, b) => {
      let comparison = 0;
      switch (commitSortField) {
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
            (riskOrder[a.risk_level || "none"] ?? 0) -
            (riskOrder[b.risk_level || "none"] ?? 0);
          break;
        case "cost_usd":
          comparison = (a.cost_usd || 0) - (b.cost_usd || 0);
          break;
      }
      return commitSortDirection === "asc" ? comparison : -comparison;
    });
  }, [projectCommits, commitSortField, commitSortDirection]);

  const handleEventSort = (field: EventSortField) => {
    if (eventSortField === field) {
      setEventSortDirection((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setEventSortField(field);
      setEventSortDirection("desc");
    }
  };

  const handleCommitSort = (field: EventSortField) => {
    if (commitSortField === field) {
      setCommitSortDirection((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setCommitSortField(field);
      setCommitSortDirection("desc");
    }
  };

  // Create stats with defaults - must be before useMemo hooks that depend on it
  const stats = statsData || {
    total_events: 0,
    total_cost: 0,
    events_today: 0,
    events_this_week: 0,
    events_this_month: 0,
    most_used_tool: null,
    tokens: { total_in: 0, total_out: 0, total: 0 },
    tool_breakdown: [],
    model_breakdown: [],
    daily_activity: [],
    projects: [],
    organizations: [],
    tool_accounts: [],
  };

  const sortedToolBreakdown = useMemo(() => {
    if (!stats.tool_breakdown) return [];
    return [...stats.tool_breakdown].sort((a, b) => (b.count || 0) - (a.count || 0));
  }, [stats.tool_breakdown]);

  const sortedModelBreakdown = useMemo(() => {
    if (!stats.model_breakdown) return [];
    return [...stats.model_breakdown].sort((a, b) => (b.tokens_total || 0) - (a.tokens_total || 0));
  }, [stats.model_breakdown]);

  // Early returns must come AFTER all hooks
  // Hold the skeleton until stats resolve so a forbidden profile never flashes identity.
  if (memberLoading || statsLoading) {
    return <ProfileSkeleton />;
  }

  if (forbidden) {
    return (
      <div className="flex flex-col items-center justify-center py-12 text-center" role="alert">
        <h2 className="text-lg font-semibold">Access denied</h2>
        <p className="mt-1 text-muted-foreground">
          You don&apos;t have permission to view this member&apos;s profile.
        </p>
        <Button asChild variant="link" className="mt-2">
          <Link to={AppRoutes.members.root}>
            <ArrowLeft className="mr-2 size-4" />
            Back to team
          </Link>
        </Button>
      </div>
    );
  }

  if (!member) {
    return (
      <div className="flex flex-col items-center justify-center py-12">
        <p className="text-muted-foreground">Member not found</p>
        <Button asChild variant="link" className="mt-2">
          <Link to={AppRoutes.members.root}>
            <ArrowLeft className="mr-2 size-4" />
            Back to team
          </Link>
        </Button>
      </div>
    );
  }

  const role = roleConfig[(member.role as MemberRole) || "member"];

  const joinDateRaw = member.createdAt;
  const formattedJoinDate = joinDateRaw
    ? formatMediumUsDate(joinDateRaw)
    : "Unknown";
  const joinDateLabel = formattedJoinDate === "—" ? "Unknown" : formattedJoinDate;

  return (
    <div className="space-y-8">
      {/* Header — hidden when embedded under User Settings (identity is shown in Profile card above). */}
      {!embedded && (
        <div className="flex items-center gap-4">
          <Avatar className="size-16 shrink-0">
            {member.user?.avatarUrl && (
              <AvatarImage src={member.user.avatarUrl} alt={member.user?.name || member.user?.email || "User"} />
            )}
            <AvatarFallback className="text-lg font-semibold bg-muted">
              {getInitials(member.user?.name, member.user?.email)}
            </AvatarFallback>
          </Avatar>
          <div className="min-w-0">
            <div className="flex flex-wrap items-center gap-2">
              <h1 className="type-h2 truncate">
                {member.user?.name || member.user?.email?.split("@")[0] || "Unknown User"}
              </h1>
              <Badge variant="secondary" className="shrink-0">
                {role.label}
              </Badge>
            </div>
            <p className="mt-0.5 type-body text-muted-foreground">
              Joined {joinDateLabel}
            </p>
          </div>
        </div>
      )}

      {/* Usage — Tool / Model tab toggle */}
      <Card className="border-0 shadow-none">
        <CardHeader className="flex flex-row items-center justify-between space-y-0">
          <CardTitle className="type-body-lg">Usage</CardTitle>
          <div className="flex rounded-xl border border-border bg-muted/20 p-1">
            <Button
              variant="ghost"
              size="sm"
              className={cn(
                "h-8 rounded-lg px-4 text-sm",
                usageTab === "tool" && "border border-border font-medium text-foreground"
              )}
              onClick={() => setUsageTab("tool")}
            >
              Tool
            </Button>
            <Button
              variant="ghost"
              size="sm"
              className={cn(
                "h-8 rounded-lg px-4 text-sm",
                usageTab === "model" && "border border-border font-medium text-foreground"
              )}
              onClick={() => setUsageTab("model")}
            >
              Model
            </Button>
          </div>
        </CardHeader>
        <CardContent>
          {usageTab === "tool" ? (
            sortedToolBreakdown.length > 0 ? (
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead className="type-caption font-medium text-muted-foreground">Tool</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground">Events</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground">Tokens in / out</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground text-right">Cost</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {sortedToolBreakdown.map((tool) => (
                    <TableRow key={tool.tool} className="h-16">
                      <TableCell>
                        <div className="flex items-center gap-3">
                          <ProviderLogo provider={tool.tool} size="sm" showBackground />
                          <span className="font-medium">{humanizeToolName(tool.tool)}</span>
                        </div>
                      </TableCell>
                      <TableCell className="font-mono-display text-sm tabular-nums text-muted-foreground">
                        {formatCount(tool.count)}
                      </TableCell>
                      <TableCell className="font-mono-display text-sm tabular-nums text-muted-foreground">
                        {formatTokens(tool.tokens_in)} / {formatTokens(tool.tokens_out)}
                      </TableCell>
                      <TableCell className="text-right font-mono-display text-sm tabular-nums">
                        {formatCost(tool.cost)}
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            ) : (
              <p className="py-8 text-center text-sm text-muted-foreground">No tool usage data</p>
            )
          ) : sortedModelBreakdown.length > 0 ? (
            <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead className="type-caption font-medium text-muted-foreground">Model</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground text-right">Tokens</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground text-right">$/M Tokens</TableHead>
                    <TableHead className="type-caption font-medium text-muted-foreground text-right">Cost</TableHead>
                  </TableRow>
                </TableHeader>
              <TableBody>
                {sortedModelBreakdown.map((model) => (
                  <TableRow key={model.model}>
                    <TableCell className="font-medium text-sm">{model.model}</TableCell>
                    <TableCell className="text-right font-mono text-sm">
                      {formatTokens(model.tokens_total)}
                    </TableCell>
                    <TableCell className="text-right font-mono type-caption text-muted-foreground">
                      <div>${model.price_per_million_input} in</div>
                      <div>${model.price_per_million_output} out</div>
                    </TableCell>
                    <TableCell className="text-right font-mono text-sm">
                      {formatCost(model.cost)}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          ) : (
            <p className="py-8 text-center text-sm text-muted-foreground">No model data available</p>
          )}
        </CardContent>
      </Card>

      {/* Projects */}
      <div>
        <div className="flex items-center gap-2 mb-3">
          <h3 className="type-body-lg font-medium">Projects</h3>
          {(stats.projects?.length || 0) > 0 && (
            <Badge variant="secondary" className="text-xs">{stats.projects!.length}</Badge>
          )}
        </div>
        {stats.projects && stats.projects.length > 0 ? (
          <div className="space-y-3">
            {stats.projects.map((project) => (
              <Link
                key={project.id}
                to={AppRoutes.projects.detail(project.id)}
                className="group relative flex h-12 w-full items-center gap-3 px-4"
              >
                <span
                  data-slot="member-project-corner"
                  aria-hidden
                  className={cn(
                    "absolute inset-0 rounded-tl-md rounded-bl-md rounded-br-md bg-border",
                    PROJECT_CARD_CLIP,
                  )}
                />
                <span
                  aria-hidden
                  className={cn(
                    "absolute inset-[1px] rounded-tl-[5px] rounded-bl-[5px] rounded-br-[5px] bg-card group-hover:bg-muted/50",
                    PROJECT_CARD_CLIP,
                  )}
                />
                <svg
                  data-slot="member-project-left"
                  className="pointer-events-none absolute left-0 top-0 h-full w-4 overflow-visible text-border"
                  viewBox="0 0 16 48"
                  fill="none"
                  aria-hidden="true"
                >
                  <path
                    d="M15.5 0.5 H8.5 Q0.5 0.5 0.5 8.5 V39.5 Q0.5 47.5 8.5 47.5 H15.5"
                    stroke="currentColor"
                    strokeWidth="1"
                  />
                </svg>
                <svg
                  data-slot="member-project-crease"
                  className="pointer-events-none absolute right-0 top-0 h-full w-[calc(4.5rem+4px)] overflow-visible text-border"
                  viewBox="0 0 76 48"
                  fill="none"
                  aria-hidden="true"
                >
                  <path
                    d="M0 0.5 H67.5 Q75.5 0.5 75.5 8.5 V39.5 Q75.5 47.5 67.5 47.5"
                    stroke="currentColor"
                    strokeWidth="1"
                  />
                </svg>
                <FolderBoltIcon className="relative size-5 shrink-0 text-foreground" />
                <span className="relative type-label text-foreground">{project.name}</span>
              </Link>
            ))}
          </div>
        ) : (
          <p className="py-4 text-center text-sm text-muted-foreground">No projects</p>
        )}
      </div>

      {/* Recent Events */}
      <Card>
        <CardHeader className="flex flex-row items-center justify-between space-y-0">
          <div>
            <CardTitle className="type-body-lg">Recent Activity</CardTitle>
            <CardDescription>Latest events from this team member</CardDescription>
          </div>
          <Button asChild variant="outline" size="sm">
            <Link
              to={{
                pathname: AppRoutes.events.root,
                search: `?${new URLSearchParams({
                  user_id: member.user.id,
                  ...(member.user.name ? { user_name: member.user.name } : {}),
                }).toString()}`,
              }}
            >
              View all
            </Link>
          </Button>
        </CardHeader>
        <CardContent className="px-6 pb-0">
          <EventsTable
            events={sortedEvents}
            isLoading={eventsLoading}
            sortField={eventSortField}
            sortDirection={eventSortDirection}
            onSort={handleEventSort}
            onEventClick={handleEventClick}
            selectedEventId={selectedEventId}
            className="border-0 rounded-none"
          />
        </CardContent>
      </Card>

      {projectId && (
        <Card>
          <CardHeader>
            <CardTitle className="flex items-center gap-2 type-body-lg">
              <GitCommitHorizontal className="size-4" />
              Commits in {projectData?.name ?? "Project"}
            </CardTitle>
            <CardDescription>
              Commit history for this member scoped to the project
            </CardDescription>
          </CardHeader>
          <CardContent className="px-0 pb-0">
            <EventsTable
              events={sortedProjectCommits}
              isLoading={projectCommitsLoading}
              sortField={commitSortField}
              sortDirection={commitSortDirection}
              onSort={handleCommitSort}
              onEventClick={handleEventClick}
              selectedEventId={selectedEventId}
              className="border-0 rounded-none"
            />
            {projectCommitsResponse?.meta && projectCommitsResponse.meta.total_pages > 1 && (
              <div className="flex items-center justify-between px-6 py-3 text-sm text-muted-foreground">
                <div className="flex items-center gap-2">
                  <Select
                    value={String(projectCommitsPageSize)}
                    onValueChange={(v) => {
                      setProjectCommitsPageSize(Number(v));
                      setProjectCommitsPage(1);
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
                <div className="flex items-center gap-2">
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => setProjectCommitsPage((p) => Math.max(1, p - 1))}
                    disabled={projectCommitsPage === 1}
                  >
                    Previous
                  </Button>
                  <span className="text-xs">
                    Page {projectCommitsPage} of {projectCommitsResponse.meta.total_pages}
                  </span>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => setProjectCommitsPage((p) => Math.min(projectCommitsResponse.meta.total_pages, p + 1))}
                    disabled={projectCommitsPage === projectCommitsResponse.meta.total_pages}
                  >
                    Next
                  </Button>
                </div>
              </div>
            )}
          </CardContent>
        </Card>
      )}

      <EventDrawer
        eventId={selectedEventId}
        open={drawerOpen}
        onOpenChange={setDrawerOpen}
      />
    </div>
  );
}

export function MemberProfile() {
  const { id } = useParams<{ id: string }>();
  const [searchParams] = useSearchParams();
  const projectId = searchParams.get("projectId") ?? undefined;
  return <MemberProfileView key={projectId ?? ""} memberId={id ?? ""} projectId={projectId} />;
}
