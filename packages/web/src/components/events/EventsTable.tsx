import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { EventRowSkeleton } from "@/components/ui/skeletons";
import { ErrorState } from "@/components/ui/error-state";
import { SortButton, type SortDirection } from "@/components/ui/sort-button";
import { RiskBadge } from "@/components/ui/risk-badge";
import { EventTypeBadge } from "@/components/ui/event-type-badge";
import { normalizeRiskLevel } from "@/lib/riskLevel";
import { humanizeToolName, cn } from "@/lib/utils";
import {
  formatCostOrUnknown,
  formatTokenCount,
  getCostBasisLabel,
  getEventActorLabel,
} from "@/lib/formatters";
import { EventTimeCell } from "./EventTimeCell";
import { FlowSourceBadge } from "./FlowSourceBadge";
import { UnattributedLabel } from "./UnattributedLabel";
import type { UnmatchedAuthor } from "@/lib/types";

export interface EventRow {
  id: string;
  tool_name?: string;
  event_type?: string;
  attribution?: string;
  risk_level?: "critical" | "high" | "medium" | "low" | "none";
  cost_usd?: number | null;
  // Aixle Flow only: reported / estimated / credit_based.
  cost_basis?: string | null;
  created_at?: string;
  user?: { email: string; name?: string | null; avatarUrl?: string | null };
  suggested_user?: { email: string; name?: string | null; avatarUrl?: string | null } | null;
  unmatched_author?: UnmatchedAuthor | null;
  project?: { name: string };
  project_id?: string;
  repository?: { id: string; name?: string | null; fullName?: string | null } | null;
  token_count?: number | null;
  model?: string | null;
  ingest_channel?: string | null;
}

type SortField = "created_at" | "tool_name" | "risk_level" | "cost_usd";

interface EventsTableProps {
  events: EventRow[];
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
  sortField?: SortField;
  sortDirection?: SortDirection;
  onSort?: (field: SortField) => void;
  onEventClick?: (eventId: string) => void;
  selectedEventId?: string | null;
  showUserColumn?: boolean;
  showRepositoryColumn?: boolean;
  className?: string;
}

const headClassName =
  "text-muted-foreground type-caption font-medium";

export function EventsTable({
  events,
  isLoading,
  isError,
  onRetry,
  sortField,
  sortDirection,
  onSort,
  onEventClick,
  selectedEventId,
  showUserColumn = false,
  showRepositoryColumn = false,
  className,
}: EventsTableProps) {
  // Tool, Type, Risk, User (optional), Repository (optional), Project, Time, Tokens, Cost
  const columnCount = 7 + (showUserColumn ? 1 : 0) + (showRepositoryColumn ? 1 : 0);

  return (
    <div className={cn("overflow-x-auto", className)}>
      <Table className="min-w-[800px]">
        <TableHeader>
          <TableRow className="border-b border-border/50">
            <TableHead className={cn("w-[180px]", headClassName)}>
              <SortButton
                field="tool_name"
                currentField={sortField}
                currentDirection={sortDirection}
                onSort={onSort}
              >
                Tool
              </SortButton>
            </TableHead>
            <TableHead className={cn("w-[120px]", headClassName)}>Type</TableHead>
            <TableHead className={cn("w-[110px]", headClassName)}>
              <SortButton
                field="risk_level"
                currentField={sortField}
                currentDirection={sortDirection}
                onSort={onSort}
              >
                Risk
              </SortButton>
            </TableHead>
            {showUserColumn && (
              <TableHead className={cn("w-[220px]", headClassName)}>User</TableHead>
            )}
            {showRepositoryColumn && (
              <TableHead className={cn("w-[180px]", headClassName)}>Repository</TableHead>
            )}
            <TableHead className={cn("w-[140px]", headClassName)}>Project</TableHead>
            <TableHead className={cn("w-[100px]", headClassName)}>
              <SortButton
                field="created_at"
                currentField={sortField}
                currentDirection={sortDirection}
                onSort={onSort}
              >
                Time
              </SortButton>
            </TableHead>
            <TableHead className={cn("w-[80px] text-right", headClassName)}>Tokens</TableHead>
            <TableHead className={cn("w-[90px] text-right", headClassName)}>
              <SortButton
                field="cost_usd"
                currentField={sortField}
                currentDirection={sortDirection}
                onSort={onSort}
              >
                Cost
              </SortButton>
            </TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {isError ? (
            <TableRow>
              <TableCell colSpan={columnCount} className="h-40 text-center">
                <ErrorState
                  compact
                  title="Could not load events"
                  description="Something went wrong fetching the table."
                  onRetry={onRetry}
                />
              </TableCell>
            </TableRow>
          ) : isLoading ? (
            Array.from({ length: 10 }).map((_, i) => (
              <EventRowSkeleton key={i} showUserColumn={showUserColumn} />
            ))
          ) : events.length === 0 ? (
            <TableRow>
              <TableCell colSpan={columnCount} className="h-24 text-center">
                <p className="text-muted-foreground">No events found</p>
              </TableCell>
            </TableRow>
          ) : (
            events.map((event) => (
              <TableRow
                key={event.id}
                className={cn(
                  "group cursor-pointer border-b border-border/30 transition-colors hover:bg-muted/30",
                  selectedEventId === event.id && "bg-muted/50"
                )}
                onClick={() => onEventClick?.(event.id)}
              >
                <TableCell>
                  <span className="flex flex-wrap items-center gap-1.5">
                    <span className="type-label font-semibold text-foreground">
                      {humanizeToolName(event.tool_name)}
                      {event.ingest_channel === "otlp" ? " (OTEL)" : ""}
                    </span>
                    <FlowSourceBadge ingestChannel={event.ingest_channel} />
                  </span>
                </TableCell>
                <TableCell>
                  {event.event_type ? (
                    <EventTypeBadge type={event.event_type} showIcon={false} />
                  ) : (
                    <span className="type-caption text-muted-foreground">—</span>
                  )}
                </TableCell>
                <TableCell>
                  <RiskBadge level={normalizeRiskLevel(event.risk_level)} showIcon={false} />
                </TableCell>
                {showUserColumn && (
                  <TableCell>
                    {event.user ? (
                      <span className="type-caption text-foreground">{event.user.name || event.user.email}</span>
                    ) : event.suggested_user ? (
                      <span className="type-caption text-muted-foreground">{event.suggested_user.name || event.suggested_user.email}</span>
                    ) : event.attribution && event.attribution !== "unknown" ? (
                      <span className="type-caption text-muted-foreground">{getEventActorLabel({ attribution: event.attribution })}</span>
                    ) : (
                      <UnattributedLabel author={event.unmatched_author} className="type-caption" />
                    )}
                  </TableCell>
                )}
                {showRepositoryColumn && (
                  <TableCell>
                    {event.repository ? (
                      <span className="type-caption text-foreground" title={event.repository.fullName ?? undefined}>
                        {event.repository.fullName || event.repository.name || "—"}
                      </span>
                    ) : (
                      <span className="type-caption text-muted-foreground">—</span>
                    )}
                  </TableCell>
                )}
                <TableCell>
                  <span className="type-caption text-muted-foreground">
                    {event.project?.name ?? "—"}
                  </span>
                </TableCell>
                <TableCell>
                  <EventTimeCell
                    toolName={event.tool_name}
                    occurredAt={event.created_at}
                  />
                </TableCell>
                <TableCell className="text-right">
                  <span className="font-mono-display type-caption tabular-nums text-muted-foreground">
                    {formatTokenCount(event.token_count)}
                  </span>
                </TableCell>
                <TableCell className="text-right">
                  <span className="font-mono-display type-label font-semibold tabular-nums text-foreground">
                    {formatCostOrUnknown(event.cost_usd)}
                  </span>
                  {getCostBasisLabel(event.cost_basis) && (
                    <span className="block type-caption text-muted-foreground">
                      {getCostBasisLabel(event.cost_basis)}
                    </span>
                  )}
                </TableCell>
              </TableRow>
            ))
          )}
        </TableBody>
      </Table>
    </div>
  );
}
