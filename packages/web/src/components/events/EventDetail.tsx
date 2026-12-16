import React from "react";
import { Link, useNavigate } from "react-router-dom";
import {
  ArrowLeft,
  ChevronRight,
  ChevronLeft,
  User,
  Folder,
  DollarSign,
  FileText,
  Shield,
  Cpu,
  Mail,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { Separator } from "@/components/ui/separator";
import { Skeleton } from "@/components/ui/skeleton";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { RiskBadge } from "@/components/ui/risk-badge";
import { GitIcon } from "@/components/icons";
import { normalizeRiskLevel } from "@/lib/riskLevel";
import { useOrg } from "@/contexts/OrgContext";
import { EventTypeBadge } from "@/components/ui/event-type-badge";
import { cn, humanizeToolName } from "@/lib/utils";
import { FlowSourceBadge } from "./FlowSourceBadge";
import { eventRepositoryDisplay } from "@/lib/eventRepository";
import { AppRoutes } from "@/lib/routes";
import { formatCostOrUnknown, formatTokenCount, getCostBasisLabel, isDayGranularityEvent, formatEventDate, formatDateTime, getEventActorLabel, EventAttribution } from "@/lib/formatters";
import { useCurrentUser } from "@/hooks/useApi";
import { canViewEventPrompt } from "@/lib/eventAccess";
import { parseRecentCommitFields } from "@/lib/recentCommitEvent";
import { isDerivativeEvent } from "@/lib/event-types";
import { RecentCommitDetail } from "./RecentCommitDetail";
import { MetadataTable } from "./MetadataTable";
import { UnattributedLabel } from "./UnattributedLabel";
import type { UnmatchedAuthor } from "@/lib/types";
import type { EventsNavState } from "@/pages/Events";

export interface EventDetailData {
  id: string;
  tool_name?: string;
  event_type?: string;
  model?: string | null;
  risk_level?: "critical" | "high" | "medium" | "low" | "none";
  cost_usd?: number | null;
  // Aixle Flow only: reported / estimated / credit_based.
  cost_basis?: string | null;
  // Event attribution (e.g. "untracked" for a Flow row without a person).
  attribution?: string | null;
  // "partner" marks an event received from Aixle Flow.
  ingest_channel?: string | null;
  token_count?: number;
  input_tokens?: number | null;
  output_tokens?: number | null;
  cache_read_tokens?: number | null;
  cache_write_tokens?: number | null;
  created_at: string;
  user?: {
    id: string;
    email: string;
    name?: string;
  };
  project?: {
    id: string;
    name: string;
  };
  repository?: {
    name?: string | null;
    fullName?: string | null;
    url?: string | null;
  } | null;
  metadata?: Record<string, unknown> | null;
  unmatched_author?: UnmatchedAuthor | null;
  // Owner-only captured prompt text. undefined => viewer is not an owner (gated);
  // null => owner but no captured text (capture off / no row).
  event_text?: {
    user_text: string | null;
    assistant_text: string | null;
    sanitized_at: string | null;
  } | null;
}

interface EventDetailProps {
  event: EventDetailData | null;
  isLoading?: boolean;
  className?: string;
  navState?: EventsNavState;
}

function DetailRow({
  icon: Icon,
  label,
  value,
}: {
  icon: React.ComponentType<{ className?: string }>;
  label: string;
  value: React.ReactNode;
}) {
  return (
    <div className="flex items-start gap-3">
      <div className="flex size-10 shrink-0 items-center justify-center rounded-xl bg-white/[0.12]">
        <Icon className="size-6 text-foreground" />
      </div>
      <div className="min-w-0 flex-1">
        <p className="type-caption text-muted-foreground">{label}</p>
        <div className="mt-0.5 font-mono-display type-label font-medium">{value}</div>
      </div>
    </div>
  );
}

function FullContentBlock({
  label,
  content,
  emptyMessage,
}: {
  label: string;
  content: string | null | undefined;
  emptyMessage: string;
}) {
  return (
    <div className="space-y-2">
      <p className="type-label font-medium">{label}</p>
      {content ? (
        <pre className="rounded-lg bg-muted/40 p-4 text-xs font-mono-display whitespace-pre-wrap break-words">
          {content}
        </pre>
      ) : (
        <p className="rounded-md border border-dashed p-3 text-center text-xs text-muted-foreground">
          {emptyMessage}
        </p>
      )}
    </div>
  );
}

export function EventDetail({ event, isLoading, className, navState }: EventDetailProps) {
  const navigate = useNavigate();
  const { currentRole } = useOrg();
  const { data: me } = useCurrentUser();
  const isOwner = canViewEventPrompt(
    currentRole,
    Boolean(me?.globalAdmin ?? me?.super_admin),
    // The API omits `event_text` unless the caller may read it (owner or project owner).
    event?.event_text !== undefined
  );

  if (isLoading) {
    return (
      <div className={cn("space-y-6", className)}>
        <div className="space-y-2">
          <Skeleton className="h-4 w-32" />
          <Skeleton className="h-8 w-48" />
          <Skeleton className="h-4 w-40" />
        </div>
        <div className="grid grid-cols-[380px_1fr] gap-6 items-start">
          <Skeleton className="h-[400px] rounded-[14px]" />
          <Skeleton className="h-[400px] rounded-[14px]" />
        </div>
      </div>
    );
  }

  if (!event) {
    return (
      <div className={cn("flex flex-col items-center justify-center py-12", className)}>
        <p className="text-muted-foreground">Event not found</p>
        <Button asChild variant="link" className="mt-2">
          <Link to={AppRoutes.events.root}>
            <ArrowLeft className="mr-2 size-4" />
            Back to events
          </Link>
        </Button>
      </div>
    );
  }

  const formattedDate = isDayGranularityEvent(event.tool_name, event.created_at)
    ? formatEventDate(event.created_at)
    : formatDateTime(event.created_at);

  const recentCommit = parseRecentCommitFields(event.metadata, event.event_type, event.tool_name);
  const isDerivative = isDerivativeEvent(event.event_type);
  const hasUnknownTokens = [
    event.input_tokens,
    event.output_tokens,
    event.cache_read_tokens,
    event.cache_write_tokens,
  ].some((count) => count == null);
  const emptyPromptMessage = isDerivative
    ? "This event has no prompt text."
    : "Prompt capture not enabled";

  const toolLabel = humanizeToolName(event.tool_name);

  const handlePrev = () => {
    if (!navState || navState.currentIndex <= 0) return;
    const prevId = navState.eventIds[navState.currentIndex - 1];
    navigate(AppRoutes.events.detail(prevId), {
      state: { eventIds: navState.eventIds, currentIndex: navState.currentIndex - 1 },
    });
  };

  const handleNext = () => {
    if (!navState || navState.currentIndex >= navState.eventIds.length - 1) return;
    const nextId = navState.eventIds[navState.currentIndex + 1];
    navigate(AppRoutes.events.detail(nextId), {
      state: { eventIds: navState.eventIds, currentIndex: navState.currentIndex + 1 },
    });
  };

  return (
    <div className={cn("space-y-6", className)}>
      {/* Page header */}
      <div className="flex items-start justify-between">
        <div>
          {/* Breadcrumb */}
          <div className="flex items-center gap-1 text-sm text-muted-foreground mb-2">
            <Link to={AppRoutes.events.root} className="hover:text-foreground transition-colors">
              Events
            </Link>
            <ChevronRight className="size-3.5" />
            <span className="text-foreground">{toolLabel}</span>
          </div>
          <h1 className="type-h2">{toolLabel}</h1>
          <div className="mt-1.5 flex items-center gap-2 text-sm text-muted-foreground">
            <EventTypeBadge type={event.event_type} />
            <FlowSourceBadge ingestChannel={event.ingest_channel} />
            <span>· {formattedDate}</span>
          </div>
        </div>

        {navState && (
          <div className="flex items-center gap-1 mt-1">
            <Button
              variant="ghost"
              size="icon"
              className="size-8"
              onClick={handlePrev}
              disabled={navState.currentIndex <= 0}
              aria-label="Previous event"
            >
              <ChevronLeft className="size-4" />
            </Button>
            <Button
              variant="ghost"
              size="icon"
              className="size-8"
              onClick={handleNext}
              disabled={navState.currentIndex >= navState.eventIds.length - 1}
              aria-label="Next event"
            >
              <ChevronRight className="size-4" />
            </Button>
          </div>
        )}
      </div>

      {/* Two-column layout */}
      <div className="grid grid-cols-[380px_1fr] gap-6 items-start">
        {/* Left: Details card */}
        <div className="rounded-[14px] border bg-card p-6 space-y-5">
          <h2 className="type-body-lg font-medium">Details</h2>
          <div className="space-y-4">
            <DetailRow
              icon={User}
              label="User"
              value={
                event.user ? (
                  <span>{event.user.name || event.user.email}</span>
                ) : event.attribution === EventAttribution.UNTRACKED ? (
                  <span className="text-muted-foreground">{getEventActorLabel({ attribution: event.attribution })}</span>
                ) : (
                  <UnattributedLabel author={event.unmatched_author} />
                )
              }
            />
            <DetailRow
              icon={Mail}
              label="Email"
              value={
                event.user?.email ? (
                  <span className="break-all">{event.user.email}</span>
                ) : (
                  <span className="text-muted-foreground">—</span>
                )
              }
            />
            <DetailRow
              icon={Folder}
              label="Project"
              value={
                event.project ? (
                  <Link
                    to={AppRoutes.projects.detail(event.project.id)}
                    className="text-primary hover:underline"
                  >
                    {event.project.name}
                  </Link>
                ) : (
                  <span className="text-muted-foreground">None</span>
                )
              }
            />
            <DetailRow
              icon={GitIcon}
              label="Repository"
              value={(() => {
                const repo = eventRepositoryDisplay({
                  repository: event.repository,
                  metadata: event.metadata,
                });
                if (!repo) return <span>None</span>;
                if (repo.href) {
                  return (
                    <a
                      href={repo.href}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="text-primary hover:underline break-all"
                    >
                      {repo.label}
                    </a>
                  );
                }
                return <span className="break-all">{repo.label}</span>;
              })()}
            />
            <DetailRow
              icon={Shield}
              label="Risk Level"
              value={<RiskBadge level={normalizeRiskLevel(event.risk_level)} showBackground />}
            />
          </div>

          <Separator />

          <div className="space-y-4">
            <DetailRow
              icon={DollarSign}
              label="Cost"
              value={
                <span>
                  {formatCostOrUnknown(event.cost_usd)}
                  {getCostBasisLabel(event.cost_basis) && (
                    <span className="block type-caption text-muted-foreground">
                      {getCostBasisLabel(event.cost_basis)}
                    </span>
                  )}
                </span>
              }
            />
            <DetailRow
              icon={FileText}
              label="Tokens In"
              value={<span>{formatTokenCount(event.input_tokens)}</span>}
            />
            <DetailRow
              icon={FileText}
              label="Tokens Out"
              value={<span>{formatTokenCount(event.output_tokens)}</span>}
            />
            <DetailRow
              icon={FileText}
              label="Cache Read Tokens"
              value={<span className="font-mono-display">{formatTokenCount(event.cache_read_tokens)}</span>}
            />
            <DetailRow
              icon={FileText}
              label="Cache Write Tokens"
              value={<span className="font-mono-display">{formatTokenCount(event.cache_write_tokens)}</span>}
            />
            {hasUnknownTokens && (
              <p className="type-caption text-muted-foreground">Token counts were not reported for this event.</p>
            )}
            {event.model && event.model !== "unknown" && (
              <DetailRow
                icon={Cpu}
                label="Model"
                value={<span>{event.model}</span>}
              />
            )}
          </div>
        </div>

        {/* Right: Content card */}
        <div className="rounded-[14px] border bg-card p-6 space-y-1">
          {recentCommit && (
            <div className="mb-6">
              <RecentCommitDetail commit={recentCommit} />
              <Separator className="mt-6" />
            </div>
          )}

          {!isOwner ? (
            <>
              <div className="mb-4">
                <h2 className="type-body-lg font-medium">Content</h2>
                <p className="type-caption text-muted-foreground mt-0.5">
                  Captured prompt text and event metadata
                </p>
              </div>
              <p className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">
                Prompt content is visible to organization owners, project owners and project viewers only.
              </p>
            </>
          ) : (
            <Tabs defaultValue={isDerivative ? "metadata" : "prompt"}>
              <div className="flex items-start justify-between mb-4">
                <div>
                  <h2 className="type-body-lg font-medium">Content</h2>
                  <p className="type-caption text-muted-foreground mt-0.5">
                    {isDerivative
                      ? "This event has no prompt text."
                      : "Captured prompt text and event metadata"}
                  </p>
                </div>
                <TabsList className="h-auto border rounded-xl bg-transparent p-1 shrink-0">
                  {!isDerivative && (
                    <TabsTrigger
                      value="prompt"
                      className="rounded-lg px-3 h-7 text-sm data-[state=active]:bg-muted data-[state=active]:text-foreground data-[state=active]:shadow-none"
                    >
                      Prompt
                    </TabsTrigger>
                  )}
                  <TabsTrigger
                    value="metadata"
                    className="rounded-lg px-3 h-7 text-sm data-[state=active]:bg-muted data-[state=active]:text-foreground data-[state=active]:shadow-none"
                  >
                    Metadata
                  </TabsTrigger>
                </TabsList>
              </div>

              {!isDerivative && (
                <TabsContent value="prompt" className="mt-0 space-y-4">
                  <FullContentBlock
                    label="User"
                    content={event.event_text?.user_text ?? null}
                    emptyMessage={event.event_text ? "No user text captured" : emptyPromptMessage}
                  />
                  <FullContentBlock
                    label="Assistant"
                    content={event.event_text?.assistant_text ?? null}
                    emptyMessage={event.event_text ? "No assistant text captured" : emptyPromptMessage}
                  />
                </TabsContent>
              )}

              <TabsContent value="metadata" className="mt-0">
                <MetadataTable metadata={event.metadata} />
              </TabsContent>
            </Tabs>
          )}
        </div>
      </div>
    </div>
  );
}
