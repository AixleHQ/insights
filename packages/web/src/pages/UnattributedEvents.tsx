import { useState, useMemo, useEffect, useCallback } from "react";
import { Link, Navigate } from "react-router-dom";
import {
  ArrowLeft,
  Check,
  CheckCircle,
  CheckSquare,
  X,
  ChevronDown,
  HelpCircle,
  Link2,
  RefreshCw,
  Search,
  SlidersHorizontal,
  UserX,
} from "lucide-react";
import { useQueryClient } from "@tanstack/react-query";
import { useOrg } from "@/contexts/OrgContext";
import {
  useUnattributedEvents,
  useOrganizationMembers,
  useAttributeEvent,
  useBulkAttributeEvents,
  useEventsUnmappedActors,
  useEventsMapActor,
  useCurrentUser,
  queryKeys,
  type UnattributedEventsParams,
} from "@/hooks/useApi";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import { EventTypeBadge } from "@/components/ui/event-type-badge";
import { CircleProgress } from "@/components/ui/circle-progress";
import { SortButton, type SortDirection } from "@/components/ui/sort-button";
import { Skeleton } from "@/components/ui/skeleton";
import { Card, CardContent } from "@/components/ui/card";
import { AttributionRunControl } from "@/components/events/AttributionRunControl";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from "@/components/ui/command";
import { RiskBadge } from "@/components/dashboard";
import { normalizeRiskLevel } from "@/lib/riskLevel";
import { formatCost, formatCount } from "@/lib/formatters";
import { AppRoutes } from "@/lib/routes";
import { humanizeToolName, cn } from "@/lib/utils";
import { EmptyState } from "@/components/ui/empty-state";
import { toast } from "sonner";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { UserAvatar } from "@/components/ui/user-avatar";
import { EventTimeCell } from "@/components/events/EventTimeCell";

type UnattributedSortField = "tool_name" | "risk_level" | "cost_usd" | "created_at" | "suggested_user" | "confidence";

const headClassName = "text-muted-foreground type-caption font-medium";

function showAssignedToast(title: string, description: string) {
  toast.custom((id) => (
    <div className="relative flex items-center gap-3 rounded-lg border border-[#2a3d2e] bg-[#14201a] px-4 py-3.5 shadow-lg w-[680px] max-w-[90vw]">
      <Check className="size-4 shrink-0 text-green-500" />
      <div className="flex-1 min-w-0 pr-8">
        <p className="text-sm font-semibold text-white leading-snug">{title}</p>
        <p className="text-sm text-zinc-400 leading-snug whitespace-nowrap overflow-hidden text-ellipsis">{description}</p>
      </div>
      <button
        onClick={() => toast.dismiss(id)}
        className="absolute right-3 top-1/2 -translate-y-1/2 text-zinc-500 hover:text-zinc-300 transition-colors"
        aria-label="Close"
      >
        <X className="size-3.5" />
      </button>
    </div>
  ));
}

function UserPlusIcon({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" className={className}>
      <circle cx="6.5" cy="4.5" r="2.5" />
      <path d="M2 14 L2 11 Q2 8.5 4 8.5 L8 8.5" />
      <path d="M11 10v4M9 12h4" />
    </svg>
  );
}

const riskLevelOrder: Record<string, number> = {
  critical: 4,
  high: 3,
  medium: 2,
  low: 1,
  none: 0,
};

const CORRELATION_METHOD_LABELS: Record<string, string> = {
  direct_user_id: "Direct ID",
  email: "Email",
  tool_account: "Tool Account",
  git_email: "Git Email",
  machine_id: "Machine ID",
  ip_address: "IP Address",
  manual: "Manual",
};

const TOOL_OPTIONS = [
  "claude_code",
  "cursor",
  "windsurf",
  "github_copilot",
  "aider",
  "continue",
  "cody",
  "tabnine",
  "amazon_q",
  "openrouter_api",
  "anthropic_api",
  "openai_api",
  "gemini_api",
  "bedrock_api",
];

const MIN_CONFIDENCE_OPTIONS = [
  { label: "Any", value: "" },
  { label: "≥ 50%", value: "0.5" },
  { label: "≥ 70%", value: "0.7" },
  { label: "≥ 85%", value: "0.85" },
  { label: "≥ 90%", value: "0.9" },
];

const ALLOWED_CONFIDENCE_VALUES = new Set(MIN_CONFIDENCE_OPTIONS.map((o) => o.value || "any"));


function getUserInitials(user: { name: string | null; email: string }): string {
  if (user.name) {
    return user.name
      .split(" ")
      .slice(0, 2)
      .map((n) => n[0])
      .join("")
      .toUpperCase();
  }
  return user.email.slice(0, 2).toUpperCase();
}

function memberAssigneeId(m: {
  userId?: string;
  user_id?: string;
  user?: { id?: string };
}): string | undefined {
  return m.userId ?? m.user_id ?? m.user?.id;
}

function EventSkeleton({ showAdminColumns }: { showAdminColumns: boolean }) {
  return (
    <TableRow className="skeleton-block">
      <TableCell>
        <Skeleton className="h-4 w-24" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-4 w-20" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-5 w-16" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-4 w-32" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-4 w-16" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-4 w-16" />
      </TableCell>
      <TableCell>
        <Skeleton className="h-4 w-14" />
      </TableCell>
      {showAdminColumns && (
        <TableCell>
          <Skeleton className="h-8 w-32" />
        </TableCell>
      )}
    </TableRow>
  );
}

const ATTRIBUTION_LOOKBACK_DAYS = 7;

function AttributionHelpCard() {
  return (
    <Card className="border-warning/20 bg-warning/5">
      <CardContent className="flex items-start gap-4 p-4">
        <HelpCircle className="size-5 mt-0.5 text-warning shrink-0" />
        <div className="space-y-1 text-sm">
          <p className="font-medium text-warning">
            Why are events not assigned?
          </p>
          <p className="text-muted-foreground">
            Events become unassigned when they can&apos;t be matched to a member account. Common causes:
          </p>
          <ul className="list-disc pl-4 space-y-1 text-muted-foreground">
            <li>
              <span className="font-medium">Git author email doesn&apos;t match a member.</span>{" "}
              Align the commit email with the member&apos;s Aixle Insights account, or use a personal address instead of{" "}
              <code className="text-xs">@users.noreply.github.com</code>.
            </li>
            <li>
              <span className="font-medium">AWS identity isn&apos;t an email.</span>{" "}
              Bedrock events match on an email-shaped IAM session name. IAM users, EC2/ECS roles, and CI roles don&apos;t carry one — use AWS SSO so the session name is the member&apos;s email.
            </li>
            <li>
              <span className="font-medium">Member isn&apos;t in the organization yet.</span>{" "}
              Invite them from Settings → Members.
            </li>
          </ul>
          <p className="text-muted-foreground">
            Automatic matching is retried every hour for events from the last {ATTRIBUTION_LOOKBACK_DAYS} days, so
            once the cause is fixed they are assigned on the next run. Older events are not retried.
          </p>
          <p className="text-muted-foreground">
            You can also assign events manually using the row actions below.
          </p>
        </div>
      </CardContent>
    </Card>
  );
}

interface UnattributedEventsProps {
  embedded?: boolean;
  toolFilter?: string;
  startDate?: string;
  endDate?: string;
  minConfidence?: number;
  search?: string;
  /** Called when bulk-selection changes; parent can render the assign button elsewhere. */
  onBulkAssignChange?: (assign: (() => void) | null, count: number) => void;
  /** Called when a row is clicked to open event detail. */
  onEventClick?: (eventId: string) => void;
  /** Called to expose the assign-dialog opener to the parent. */
  onAssignReady?: (fn: (eventId: string) => void) => void;
}

export function UnattributedEvents({
  embedded = false,
  toolFilter: externalToolFilter,
  startDate: externalStartDate,
  endDate: externalEndDate,
  minConfidence: externalMinConfidence,
  search: externalSearch,
  onBulkAssignChange,
  onEventClick,
  onAssignReady,
}: UnattributedEventsProps) {
  const { currentOrg, hasRole } = useOrg();
  const { data: currentUser, isLoading: isLoadingMe } = useCurrentUser();
  const isOrgOwner = hasRole(["owner"]);
  const isPlatformAdmin = Boolean(
    currentUser?.globalAdmin ?? currentUser?.super_admin
  );
  const canManageAttribution = isOrgOwner || (!isLoadingMe && isPlatformAdmin);
  const queryClient = useQueryClient();
  const [internalSearch, setInternalSearch] = useState("");
  const search = embedded ? (externalSearch ?? "") : internalSearch;
  const [sortField, setSortField] = useState<UnattributedSortField>("created_at");
  const [sortDirection, setSortDirection] = useState<SortDirection>("desc");
  const [assignDialogOpen, setAssignDialogOpen] = useState(false);
  const [selectedEventId, setSelectedEventId] = useState<string | null>(null);
  const [selectedUserId, setSelectedUserId] = useState<string>("");
  const [memberSearch, setMemberSearch] = useState("");
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  const [assignError, setAssignError] = useState<string | null>(null);

  // Server-side filters — internal state used only in standalone mode
  const [toolFilter, setToolFilter] = useState("");
  const [startDate, setStartDate] = useState("");
  const [endDate, setEndDate] = useState("");
  const [minConfidence, setMinConfidence] = useState("");
  const [page, setPage] = useState(1);
  const pageSize = 25;

  const resolvedToolFilter = embedded ? (externalToolFilter ?? "") : toolFilter;
  const resolvedStartDate = embedded ? (externalStartDate ?? "") : startDate;
  const resolvedEndDate = embedded ? (externalEndDate ?? "") : endDate;
  const resolvedMinConfidence = embedded
    ? (externalMinConfidence != null ? String(externalMinConfidence) : "")
    : minConfidence;

  const filterKey = [resolvedToolFilter, resolvedStartDate, resolvedEndDate, resolvedMinConfidence, sortField, sortDirection, search].join("|");
  const [prevFilterKey, setPrevFilterKey] = useState(filterKey);
  if (prevFilterKey !== filterKey) {
    setPrevFilterKey(filterKey);
    setPage(1);
  }

  const apiParams: UnattributedEventsParams = {
    toolName: resolvedToolFilter || undefined,
    startDate: resolvedStartDate || undefined,
    endDate: resolvedEndDate || undefined,
    minConfidence: resolvedMinConfidence ? parseFloat(resolvedMinConfidence) : undefined,
    page,
    per_page: pageSize,
  };

  const canFetchUnattributed =
    !!currentOrg?.id &&
    (isOrgOwner || (!isLoadingMe && isPlatformAdmin));

  const { data: response, isLoading, isFetching } = useUnattributedEvents(
    currentOrg?.id || "",
    apiParams,
    { enabled: canFetchUnattributed }
  );
  const events = useMemo(() => response?.data ?? [], [response]);
  const meta = response?.meta;
  const totalCount = meta?.total_count ?? 0;
  const totalPages = meta?.total_pages ?? 1;
  const { data: members } = useOrganizationMembers(currentOrg?.id || "", {
    enabled: canManageAttribution && !!currentOrg?.id,
  });
  const attributeEvent = useAttributeEvent(currentOrg?.id || "");
  const bulkAttributeEvents = useBulkAttributeEvents(currentOrg?.id || "");

  const { data: unmappedActors } = useEventsUnmappedActors(currentOrg?.id || "", {
    enabled: canManageAttribution && !!currentOrg?.id && !embedded,
  });
  const mapActor = useEventsMapActor(currentOrg?.id || "");
  const [linkActorDialogOpen, setLinkActorDialogOpen] = useState(false);
  const [actorToLink, setActorToLink] = useState<{ toolName: string; identifier: string } | null>(null);
  const [linkUserId, setLinkUserId] = useState<string>("");
  const [linkError, setLinkError] = useState<string | null>(null);

  const openLinkActorDialog = (toolName: string, identifier: string) => {
    setActorToLink({ toolName, identifier });
    setLinkUserId("");
    setLinkError(null);
    setLinkActorDialogOpen(true);
  };

  const handleLinkActor = async () => {
    if (!actorToLink || !linkUserId) return;
    setLinkError(null);

    try {
      await mapActor.mutateAsync({
        toolName: actorToLink.toolName,
        identifier: actorToLink.identifier,
        userId: linkUserId,
      });
      setLinkActorDialogOpen(false);
      setActorToLink(null);
      setLinkUserId("");
      toast.success("Linked to member — re-attributing history");
    } catch (err) {
      setLinkError(err instanceof Error ? err.message : "Linking failed");
    }
  };

  const handleSort = (field: UnattributedSortField) => {
    if (sortField === field) {
      setSortDirection((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setSortField(field);
      setSortDirection("desc");
    }
  };

  const filteredEvents = useMemo(() => {
    if (!events || !Array.isArray(events)) return [];

    let result = [...events];

    if (search) {
      const searchLower = search.toLowerCase();
      result = result.filter(
        (e) =>
          (e.toolName || "").toLowerCase().includes(searchLower) ||
          (e.model || "").toLowerCase().includes(searchLower)
      );
    }

    result.sort((a, b) => {
      let comparison = 0;
      switch (sortField) {
        case "tool_name":
          comparison = (a.toolName || "").localeCompare(b.toolName || "");
          break;
        case "risk_level":
          comparison =
            (riskLevelOrder[a.riskLevel || "none"] || 0) -
            (riskLevelOrder[b.riskLevel || "none"] || 0);
          break;
        case "cost_usd":
          comparison = (Number(a.costUsd) || 0) - (Number(b.costUsd) || 0);
          break;
        case "created_at":
          comparison =
            new Date(a.occurredAt || a.createdAt || 0).getTime() -
            new Date(b.occurredAt || b.createdAt || 0).getTime();
          break;
        case "suggested_user": {
          const aName = a.suggestedUser?.name || a.suggestedUser?.email || "";
          const bName = b.suggestedUser?.name || b.suggestedUser?.email || "";
          if (!aName && !bName) { comparison = 0; break; }
          if (!aName) { comparison = 1; break; }
          if (!bName) { comparison = -1; break; }
          comparison = aName.localeCompare(bName);
          break;
        }
        case "confidence":
          comparison = (Number(a.correlationConfidence) || 0) - (Number(b.correlationConfidence) || 0);
          break;
      }
      return sortDirection === "asc" ? comparison : -comparison;
    });

    return result;
  }, [events, search, sortField, sortDirection]);

  const hasActiveFilters = !!(search || resolvedToolFilter || resolvedStartDate || resolvedEndDate || resolvedMinConfidence);

  const handleRefresh = () => {
    queryClient.invalidateQueries({
      queryKey: queryKeys.events.unattributed(currentOrg?.id || ""),
    });
    setSelectedIds(new Set());
  };

  const openAssignDialog = useCallback((eventId: string | null, preselectedUserId?: string) => {
    setSelectedEventId(eventId);
    setSelectedUserId(preselectedUserId || "");
    setAssignError(null);
    setMemberSearch("");
    setAssignDialogOpen(true);
  }, []);

  useEffect(() => {
    onAssignReady?.(openAssignDialog);
  }, [onAssignReady, openAssignDialog]);

  useEffect(() => {
    if (!onBulkAssignChange) return;
    if (selectedIds.size > 0) {
      onBulkAssignChange(() => openAssignDialog(null), selectedIds.size);
    } else {
      onBulkAssignChange(null, 0);
    }
  }, [selectedIds.size, onBulkAssignChange, openAssignDialog]);

  const handleQuickAssign = async (eventId: string, userId: string, userName: string) => {
    if (!currentOrg) return;
    try {
      await attributeEvent.mutateAsync({ eventId, userId });
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unattributed(currentOrg.id) });
      showAssignedToast("Event assigned", `This event is now assigned to ${userName} and will appear under All.`);
    } catch {
      toast.error("Attribution failed. Please try again.");
    }
  };

  const handleAssign = async () => {
    if (!currentOrg || !selectedUserId) return;
    setAssignError(null);

    try {
      if (selectedEventId) {
        await attributeEvent.mutateAsync({ eventId: selectedEventId, userId: selectedUserId });
      } else {
        await bulkAttributeEvents.mutateAsync({
          eventIds: Array.from(selectedIds),
          userId: selectedUserId,
        });
        setSelectedIds(new Set());
      }

      const assignedMember = members?.find((m) => memberAssigneeId(m) === selectedUserId);
      const assignedName = assignedMember?.user?.name || assignedMember?.user?.email || "the selected user";
      const count = selectedEventId ? 1 : selectedIds.size;
      showAssignedToast(
        count > 1 ? "Events assigned" : "Event assigned",
        `${count > 1 ? `${count} events are` : "This event is"} now assigned to ${assignedName} and will appear under All.`
      );

      setAssignDialogOpen(false);
      setSelectedEventId(null);
      setSelectedUserId("");
    } catch (err) {
      setAssignError(err instanceof Error ? err.message : "Attribution failed");
    }
  };

  const isAssigning = attributeEvent.isPending || bulkAttributeEvents.isPending;
  const isBulkMode = selectedEventId === null;

  const permissionLoading = Boolean(currentOrg && !isOrgOwner && isLoadingMe);
  const accessDenied = Boolean(
    currentOrg && !isOrgOwner && !isLoadingMe && !isPlatformAdmin
  );


  const toolSelectValue =
    toolFilter && TOOL_OPTIONS.includes(toolFilter) ? toolFilter : "all";

  const confidenceSelectValue =
    minConfidence && ALLOWED_CONFIDENCE_VALUES.has(minConfidence)
      ? minConfidence
      : "any";

  if (permissionLoading) {
    return (
      <div className="space-y-6">
        {!embedded && (
          <div className="flex items-center gap-4">
            <Button asChild variant="ghost" size="icon">
              <Link to={AppRoutes.events.root}>
                <ArrowLeft className="size-4" />
              </Link>
            </Button>
            <h1 className="type-h3">Not Assigned</h1>
          </div>
        )}
        <div className="rounded-md border overflow-x-auto">
          <Table>
            <TableBody>
              {Array.from({ length: 5 }).map((_, i) => (
                <EventSkeleton key={i} showAdminColumns={false} />
              ))}
            </TableBody>
          </Table>
        </div>
      </div>
    );
  }

  if (accessDenied && !embedded) {
    return <Navigate to={AppRoutes.events.root} replace />;
  }

  return (
    <div className="space-y-6">
      {!embedded && (
        <div className="flex flex-col gap-4 sm:flex-row sm:items-center">
          <div className="flex items-center gap-4 flex-1">
            <Button asChild variant="ghost" size="icon">
              <Link to={AppRoutes.events.root}>
                <ArrowLeft className="size-4" />
              </Link>
            </Button>
            <div className="flex-1">
              <h1 className="type-h3">Not Assigned</h1>
              <p className="text-sm text-muted-foreground">
                Events that couldn&apos;t be automatically attributed to a user
              </p>
            </div>
          </div>
          <div className="flex items-start gap-2 self-start sm:self-auto">
            {currentOrg?.id && <AttributionRunControl orgId={currentOrg.id} />}
            <Button
              variant="outline"
              size="sm"
              onClick={handleRefresh}
              disabled={isFetching}
            >
              <RefreshCw className={`mr-2 size-4 ${isFetching ? "animate-spin" : ""}`} />
              Refresh
            </Button>
          </div>
        </div>
      )}

      <AttributionHelpCard />

      {!embedded && !!unmappedActors?.length && (
        <Card>
          <CardContent className="space-y-3 p-4">
            <p className="font-medium text-sm">Unlinked connector identities</p>
            <p className="text-sm text-muted-foreground">
              These GitHub/Bitbucket/Linear/Jira identities appear on unattributed events
              but aren&apos;t linked to a member yet. Linking one resolves matching events
              from the last {ATTRIBUTION_LOOKBACK_DAYS} days; assign older ones manually.
            </p>
            <div className="divide-y rounded-md border">
              {unmappedActors.map((actor) => (
                <div
                  key={`${actor.tool_name}:${actor.identifier}`}
                  className="flex items-center justify-between gap-3 px-3 py-2"
                >
                  <div className="min-w-0">
                    <span className="font-mono text-sm">{actor.identifier}</span>
                    <span className="ml-2 type-caption text-muted-foreground">
                      {humanizeToolName(actor.tool_name)} · {actor.event_count} event
                      {actor.event_count === 1 ? "" : "s"}
                    </span>
                  </div>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => openLinkActorDialog(actor.tool_name, actor.identifier)}
                  >
                    <Link2 className="mr-2 size-3.5" />
                    Link to member
                  </Button>
                </div>
              ))}
            </div>
          </CardContent>
        </Card>
      )}

      {/* Server-side filters — only shown in standalone mode */}
      {!embedded && (
        <div className="flex flex-wrap gap-3 items-end">
          <div className="flex items-center gap-1.5 text-sm text-muted-foreground shrink-0">
            <SlidersHorizontal className="size-4" />
            Filters
          </div>
          <Select
            value={toolSelectValue}
            onValueChange={(v) => {
              setToolFilter(v === "all" ? "" : v);
              setSelectedIds(new Set());
            }}
          >
            <SelectTrigger className="w-44 h-8 text-sm">
              <SelectValue placeholder="All tools" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">All tools</SelectItem>
              {TOOL_OPTIONS.map((t) => (
                <SelectItem key={t} value={t}>{t.replace(/_/g, " ")}</SelectItem>
              ))}
            </SelectContent>
          </Select>
          <Input
            type="date"
            value={startDate}
            onChange={(e) => { setStartDate(e.target.value); setSelectedIds(new Set()); }}
            className="w-36 h-8 text-sm"
            aria-label="Start date"
          />
          <Input
            type="date"
            value={endDate}
            onChange={(e) => { setEndDate(e.target.value); setSelectedIds(new Set()); }}
            className="w-36 h-8 text-sm"
            aria-label="End date"
          />
          <Select
            value={confidenceSelectValue}
            onValueChange={(v) => {
              setMinConfidence(v === "any" ? "" : v);
              setSelectedIds(new Set());
            }}
          >
            <SelectTrigger className="w-36 h-8 text-sm">
              <SelectValue placeholder="Any confidence" />
            </SelectTrigger>
            <SelectContent>
              {MIN_CONFIDENCE_OPTIONS.map((o) => (
                <SelectItem key={o.value || "any"} value={o.value || "any"}>{o.label}</SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      )}

      {!embedded && (
        <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
          <div className="relative flex-1 sm:max-w-sm">
            <Search className="absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              placeholder="Search by tool or model..."
              value={search}
              onChange={(e) => setInternalSearch(e.target.value)}
              className="pl-9"
            />
          </div>
          <Badge variant="outline" className="gap-1 self-start sm:self-auto">
            <UserX className="size-3" />
            {formatCount(totalCount)} not assigned
          </Badge>
        </div>
      )}
      {/* Bulk assign button rendered in the EventFilters trailing slot when embedded, inline otherwise */}
      {canManageAttribution && selectedIds.size > 0 && !embedded && (
        <Button
          size="sm"
          onClick={() => openAssignDialog(null)}
          className="self-start sm:self-auto"
        >
          <CheckSquare className="mr-2 size-4" />
          Assign {selectedIds.size} selected
        </Button>
      )}

      {/* Empty state: all events attributed, no active filters */}
      {!isLoading && filteredEvents.length === 0 && !hasActiveFilters && (
        <EmptyState
          icon={<CheckCircle className="size-8 text-muted-foreground" />}
          title="All events are attributed"
          description="Every event has been assigned to a team member — great job!"
        />
      )}

      {/* Empty state: filters active but no results */}
      {!isLoading && filteredEvents.length === 0 && hasActiveFilters && (
        <EmptyState
          icon={<Search className="size-8 text-muted-foreground" />}
          title="No matching events"
          description="Try adjusting your filters or search term."
          action={
            <Button
              variant="outline"
              size="sm"
              onClick={() => {
                setInternalSearch("");
                setToolFilter("");
                setStartDate("");
                setEndDate("");
                setMinConfidence("");
                setSelectedIds(new Set());
              }}
            >
              Clear filters
            </Button>
          }
        />
      )}

      {(isLoading || filteredEvents.length > 0) && (
        <div className="overflow-x-auto">
          <Table className="min-w-[800px]">
            <TableHeader>
              <TableRow className="border-b border-border/50">
                <TableHead className={cn("w-[180px]", headClassName)}>
                  <SortButton
                    field="tool_name"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Tool
                  </SortButton>
                </TableHead>
                <TableHead className={cn("hidden sm:table-cell w-[120px]", headClassName)}>
                  Type
                </TableHead>
                <TableHead className={cn("w-[110px]", headClassName)}>
                  <SortButton
                    field="risk_level"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Risk
                  </SortButton>
                </TableHead>
                <TableHead className={cn("hidden md:table-cell w-[220px]", headClassName)}>
                  <SortButton
                    field="suggested_user"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Suggested User
                  </SortButton>
                </TableHead>
                <TableHead className={cn("hidden md:table-cell w-[120px]", headClassName)}>
                  <SortButton
                    field="confidence"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Confidence
                  </SortButton>
                </TableHead>
                <TableHead className={cn("w-[100px]", headClassName)}>
                  <SortButton
                    field="created_at"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Time
                  </SortButton>
                </TableHead>
                <TableHead className={cn("hidden sm:table-cell w-[90px] text-right", headClassName)}>
                  <SortButton
                    field="cost_usd"
                    currentField={sortField}
                    currentDirection={sortDirection}
                    onSort={handleSort}
                  >
                    Cost
                  </SortButton>
                </TableHead>
                {canManageAttribution && (
                  <TableHead className={cn("w-[160px] text-right", headClassName)}>
                    Actions
                  </TableHead>
                )}
              </TableRow>
            </TableHeader>
            <TableBody>
              {isLoading ? (
                Array.from({ length: 5 }).map((_, i) => (
                  <EventSkeleton key={i} showAdminColumns={canManageAttribution} />
                ))
              ) : (
                filteredEvents.map((event) => {
                  const suggested = event.suggestedUser;

                  return (
                    <TableRow
                      key={event.id}
                      data-state={selectedIds.has(event.id) ? "selected" : undefined}
                      className={cn(
                        "group border-b border-border/30 transition-colors hover:bg-muted/30",
                        onEventClick && "cursor-pointer",
                        selectedIds.has(event.id) && "bg-muted/50"
                      )}
                      onClick={() => onEventClick?.(event.id)}
                    >
                      <TableCell>
                        <div>
                          <p className="type-label font-semibold text-foreground">
                            {humanizeToolName(event.toolName)}
                          </p>
                          {event.model && (
                            <p className="type-caption text-muted-foreground">{event.model}</p>
                          )}
                        </div>
                      </TableCell>
                      <TableCell className="hidden sm:table-cell">
                        {event.eventType ? (
                          <EventTypeBadge type={event.eventType} showIcon={false} />
                        ) : (
                          <span className="type-caption text-muted-foreground">—</span>
                        )}
                      </TableCell>
                      <TableCell>
                        <RiskBadge level={normalizeRiskLevel(event.riskLevel)} showIcon={false} />
                      </TableCell>
                      <TableCell className="hidden md:table-cell">
                        {suggested ? (
                          <UserAvatar name={suggested.name} email={suggested.email} avatarUrl={suggested.avatarUrl} suggested />
                        ) : (
                          <span className="type-caption text-muted-foreground">—</span>
                        )}
                      </TableCell>
                      <TableCell className="hidden md:table-cell">
                        {event.correlationConfidence != null ? (
                          <Tooltip>
                            <TooltipTrigger asChild>
                              <div className="flex items-center gap-2 w-fit cursor-default">
                                <CircleProgress value={Number(event.correlationConfidence)} size={14} className="text-foreground" />
                                <span className="type-caption tabular-nums text-muted-foreground">
                                  {Math.round(Number(event.correlationConfidence) * 100)}%
                                </span>
                              </div>
                            </TooltipTrigger>
                            {event.correlationMethod && (
                              <TooltipContent>
                                via {CORRELATION_METHOD_LABELS[event.correlationMethod] ?? event.correlationMethod}
                              </TooltipContent>
                            )}
                          </Tooltip>
                        ) : (
                          <span className="type-caption text-muted-foreground">—</span>
                        )}
                      </TableCell>
                      <TableCell>
                        <EventTimeCell
                          toolName={event.toolName}
                          occurredAt={event.occurredAt || event.createdAt}
                        />
                      </TableCell>
                      <TableCell className="hidden sm:table-cell text-right">
                        <span className="font-mono-display type-label font-semibold tabular-nums text-foreground">
                          {formatCost(event.costUsd)}
                        </span>
                      </TableCell>
                      {canManageAttribution && (
                        <TableCell className="text-right" onClick={(e) => e.stopPropagation()}>
                          {suggested ? (
                            <div className="flex items-center rounded-md border bg-background shadow-xs dark:bg-input/30 dark:border-input overflow-hidden w-fit ml-auto">
                              <button
                                className="flex items-center gap-2 px-3 h-8 type-label font-medium hover:bg-accent dark:hover:bg-input/50 transition-colors disabled:opacity-50"
                                onClick={() => handleQuickAssign(event.id, suggested.id, suggested.name || suggested.email)}
                                disabled={attributeEvent.isPending}
                              >
                                <div className="size-5 rounded-full bg-primary/10 flex items-center justify-center text-[9px] font-semibold text-primary shrink-0">
                                  {getUserInitials(suggested)}
                                </div>
                                Assign
                              </button>
                              <div className="w-px h-8 bg-border dark:bg-input" />
                              <DropdownMenu>
                                <DropdownMenuTrigger asChild>
                                  <button className="flex items-center justify-center w-8 h-8 hover:bg-accent dark:hover:bg-input/50 transition-colors">
                                    <ChevronDown className="size-3.5 text-muted-foreground" />
                                  </button>
                                </DropdownMenuTrigger>
                                <DropdownMenuContent align="end" className="w-44">
                                  <DropdownMenuItem onClick={() => openAssignDialog(event.id)}>
                                    <UserPlusIcon className="size-3.5 mr-2" />
                                    Choose member…
                                  </DropdownMenuItem>
                                </DropdownMenuContent>
                              </DropdownMenu>
                            </div>
                          ) : (
                            <div className="flex items-center rounded-md border bg-background shadow-xs dark:bg-input/30 dark:border-input overflow-hidden w-fit ml-auto">
                              <button
                                className="flex items-center gap-2 px-3 h-8 type-label font-medium hover:bg-accent dark:hover:bg-input/50 transition-colors"
                                onClick={() => openAssignDialog(event.id)}
                              >
                                <UserPlusIcon className="size-3.5 text-muted-foreground" />
                                Assign to…
                              </button>
                            </div>
                          )}
                        </TableCell>
                      )}
                    </TableRow>
                  );
                })
              )}
            </TableBody>
          </Table>
        </div>
      )}

      {totalPages > 1 && (
        <div className="flex items-center justify-end gap-2 pt-2">
          <Button
            variant="outline"
            size="sm"
            onClick={() => { setPage((p) => Math.max(1, p - 1)); setSelectedIds(new Set()); }}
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
            onClick={() => { setPage((p) => Math.min(totalPages, p + 1)); setSelectedIds(new Set()); }}
            disabled={page === totalPages}
          >
            Next
          </Button>
        </div>
      )}

      <Dialog open={assignDialogOpen} onOpenChange={setAssignDialogOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>
              {isBulkMode
                ? `Assign ${selectedIds.size} Events to User`
                : "Assign Event to User"}
            </DialogTitle>
          </DialogHeader>
          <div className="-mx-6 border-t border-border" />
          <DialogDescription>
            {isBulkMode
              ? `Select a team member to attribute ${selectedIds.size} selected events to.`
              : "Select a team member to attribute this event to."}
          </DialogDescription>
          <div className="relative">
            <Search className="absolute left-3 top-1/2 -translate-y-1/2 size-4 text-muted-foreground" />
            <Input
              placeholder="Search members..."
              className="pl-9 pr-16"
              value={memberSearch}
              onChange={(e) => setMemberSearch(e.target.value)}
            />
            <kbd className="absolute right-3 top-1/2 -translate-y-1/2 pointer-events-none inline-flex h-5 items-center gap-1 rounded border border-border bg-muted px-1.5 font-mono text-[10px] text-muted-foreground select-none">
              ⌘K
            </kbd>
          </div>
          <div className="space-y-2 max-h-72 overflow-y-auto pr-1">
            {members
              ?.filter((member) => {
                const uid = memberAssigneeId(member);
                if (!uid) return false;
                if (!memberSearch) return true;
                const name = member.user?.name ?? "";
                const email = member.user?.email ?? "";
                const q = memberSearch.toLowerCase();
                return name.toLowerCase().includes(q) || email.toLowerCase().includes(q);
              })
              .map((member) => {
                const uid = memberAssigneeId(member)!;
                const name = member.user?.name ?? null;
                const email = member.user?.email ?? uid;
                const isSelected = selectedUserId === uid;
                return (
                  <button
                    key={member.id}
                    type="button"
                    onClick={() => setSelectedUserId(uid)}
                    className={cn(
                      "w-full flex items-center gap-3 p-3 rounded-lg border text-left transition-colors hover:bg-muted/30",
                      isSelected ? "border-foreground" : "border-border"
                    )}
                  >
                    <Check className={cn("size-4 shrink-0", isSelected ? "text-foreground" : "invisible")} />
                    <UserAvatar name={name} email={email} avatarUrl={member.user?.avatarUrl} showName={false} size="md" />
                    <div className="flex flex-col min-w-0">
                      {name && <span className="text-sm font-medium truncate">{name}</span>}
                      <span className="text-xs text-muted-foreground truncate">{email}</span>
                    </div>
                  </button>
                );
              })}
            {members?.filter((m) => memberAssigneeId(m)).length === 0 && (
              <p className="text-sm text-muted-foreground text-center py-4">No members found.</p>
            )}
          </div>
          {assignError && (
            <p className="text-sm text-destructive px-1">{assignError}</p>
          )}
          <div className="-mx-6 border-t border-border" />
          <DialogFooter>
            <Button variant="outline" onClick={() => setAssignDialogOpen(false)}>
              Cancel
            </Button>
            <Button onClick={handleAssign} disabled={!selectedUserId || isAssigning} className="bg-white text-black hover:bg-white/90 disabled:bg-white/40 disabled:text-black/50">
              {isAssigning
                ? "Assigning..."
                : isBulkMode
                  ? `Assign ${selectedIds.size} Events`
                  : "Assign to…"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={linkActorDialogOpen} onOpenChange={setLinkActorDialogOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Link identity to member</DialogTitle>
            <DialogDescription>
              {actorToLink && (
                <>
                  Bind <span className="font-mono">{actorToLink.identifier}</span> (
                  {humanizeToolName(actorToLink.toolName)}) to a team member. Every matching
                  unattributed event — past and future — will be attributed to them.
                </>
              )}
            </DialogDescription>
          </DialogHeader>
          <div className="py-2">
            <Command className="rounded-md border">
              <CommandInput placeholder="Search members..." />
              <CommandList>
                <CommandEmpty>No members found.</CommandEmpty>
                <CommandGroup>
                  {members?.flatMap((member) => {
                    const uid = memberAssigneeId(member);
                    if (!uid) return [];
                    const name = member.user?.name ?? null;
                    const email = member.user?.email ?? uid;
                    return [
                      <CommandItem
                        key={member.id}
                        value={name ? `${name} ${email}` : email}
                        onSelect={() => setLinkUserId(uid)}
                      >
                        <div className="flex items-center gap-2 flex-1">
                          <div className="size-6 rounded-full bg-primary/10 flex items-center justify-center text-[10px] font-semibold text-primary shrink-0">
                            {getUserInitials({ name, email })}
                          </div>
                          <div className="flex flex-col min-w-0">
                            {name && <span className="text-sm font-medium truncate">{name}</span>}
                            <span className="text-xs text-muted-foreground truncate">{email}</span>
                          </div>
                        </div>
                        {linkUserId === uid && <Check className="size-4 shrink-0 text-primary" />}
                      </CommandItem>,
                    ];
                  })}
                </CommandGroup>
              </CommandList>
            </Command>
          </div>
          {linkError && <p className="text-sm text-destructive px-1">{linkError}</p>}
          <DialogFooter>
            <Button variant="outline" onClick={() => setLinkActorDialogOpen(false)}>
              Cancel
            </Button>
            <Button onClick={handleLinkActor} disabled={!linkUserId || mapActor.isPending}>
              {mapActor.isPending ? "Linking..." : "Link"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
