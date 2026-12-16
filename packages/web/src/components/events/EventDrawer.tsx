import React from "react";
import { Link } from "react-router-dom";
import {
  User,
  Folder,
  DollarSign,
  FileText,
  Shield,
  Cpu,
  Mail,
  ExternalLink,
  ChevronLeft,
  ChevronRight,
} from "lucide-react";
import {
  Sheet,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetDescription,
} from "@/components/ui/sheet";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { ScrollArea } from "@/components/ui/scroll-area";
import { RiskBadge } from "@/components/ui/risk-badge";
import { GitIcon } from "@/components/icons";
import { normalizeRiskLevel } from "@/lib/riskLevel";
import { eventRepositoryDisplay } from "@/lib/eventRepository";
import { useOrg } from "@/contexts/OrgContext";
import { useEvent } from "@/hooks/useApi";
import { EventTypeBadge } from "@/components/ui/event-type-badge";
import { FlowSourceBadge } from "./FlowSourceBadge";
import { cn, humanizeToolName } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import { formatCostOrUnknown, formatTokenCount, getCostBasisLabel, formatDateTime, getEventActorLabel, EventAttribution } from "@/lib/formatters";
import { canViewEventPrompt } from "@/lib/eventAccess";
import { parseRecentCommitFields } from "@/lib/recentCommitEvent";
import { isDerivativeEvent } from "@/lib/event-types";
import { RecentCommitDetail } from "./RecentCommitDetail";
import { MetadataTable } from "./MetadataTable";
import { UnattributedLabel } from "./UnattributedLabel";
import type { EventsNavState } from "@/pages/Events";

interface EventDrawerProps {
  eventId: string | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onNavigate?: (direction: "prev" | "next") => void;
  hasPrev?: boolean;
  hasNext?: boolean;
  onAssign?: (eventId: string) => void;
  eventIds?: string[];
  eventIndex?: number;
  // AIX-861: when the drawer is opened from a single-project view, scope the
  // detail fetch so a non-contributor author is masked as Unattributed.
  projectId?: string;
}

function DetailCell({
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

function DrawerSkeleton() {
  return (
    <div className="space-y-4 p-4">
      <div className="space-y-2">
        <Skeleton className="h-5 w-40" />
        <Skeleton className="h-4 w-28" />
      </div>
      <div className="rounded-[14px] border bg-card p-6 space-y-5">
        <Skeleton className="h-4 w-16" />
        <div className="grid grid-cols-2 gap-x-6 gap-y-5">
          {Array.from({ length: 8 }).map((_, i) => (
            <div key={i} className="flex items-start gap-3">
              <Skeleton className="size-8 rounded-lg" />
              <div className="space-y-1">
                <Skeleton className="h-3 w-12" />
                <Skeleton className="h-4 w-24" />
              </div>
            </div>
          ))}
        </div>
      </div>
      <Skeleton className="h-64 w-full rounded-[14px]" />
    </div>
  );
}

export function EventDrawer({
  eventId,
  open,
  onOpenChange,
  onNavigate,
  hasPrev = false,
  hasNext = false,
  onAssign: _onAssign,
  eventIds,
  eventIndex,
  projectId,
}: EventDrawerProps) {
  const { currentOrg, currentRole } = useOrg();
  const { data: event, isLoading } = useEvent(currentOrg?.id || "", eventId || "", projectId);
  // The API omits `eventText` unless the caller may read it (owner or project owner).
  const isOwner = canViewEventPrompt(currentRole, false, event?.eventText !== undefined);

  const formattedDate = formatDateTime(event?.occurredAt || event?.createdAt);

  const recentCommit = event
    ? parseRecentCommitFields(event.metadata, event.eventType, event.toolName)
    : null;
  const isDerivative = event ? isDerivativeEvent(event.eventType) : false;
  const hasUnknownTokens = event
    ? [event.inputTokens, event.outputTokens, event.cacheReadTokens, event.cacheWriteTokens].some(
        (count) => count == null,
      )
    : false;
  const emptyPromptMessage = isDerivative
    ? "This event has no prompt text."
    : "No prompt text. Prompt capture is not enabled for this event.";

  const navState: EventsNavState | undefined =
    eventIds && eventIndex !== undefined
      ? { eventIds, currentIndex: eventIndex }
      : undefined;

  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent
        side="right"
        className="w-full sm:max-w-xl md:max-w-2xl flex flex-col p-0"
        showCloseButton={false}
      >
        {isLoading || !event ? (
          <>
            <SheetHeader className="sr-only">
              <SheetTitle>Event details</SheetTitle>
              <SheetDescription>Loading event details</SheetDescription>
            </SheetHeader>
            <DrawerSkeleton />
          </>
        ) : (
          <>
            {/* Header */}
            <SheetHeader className="border-b px-6 py-4">
              <div className="flex items-start justify-between gap-4">
                <div className="min-w-0 flex-1">
                  <SheetTitle className="truncate text-base font-medium">
                    {humanizeToolName(event.toolName)}
                  </SheetTitle>
                  <SheetDescription className="mt-1 flex flex-wrap items-center gap-2">
                    <EventTypeBadge type={event.eventType} />
                    <FlowSourceBadge ingestChannel={event.ingestChannel} />
                    <span>· {formattedDate}</span>
                  </SheetDescription>
                </div>
                <div className="flex items-center gap-1">
                  {onNavigate && (
                    <>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-7"
                        onClick={() => onNavigate("prev")}
                        disabled={!hasPrev}
                      >
                        <ChevronLeft className="size-4" />
                        <span className="sr-only">Previous event</span>
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-7"
                        onClick={() => onNavigate("next")}
                        disabled={!hasNext}
                      >
                        <ChevronRight className="size-4" />
                        <span className="sr-only">Next event</span>
                      </Button>
                    </>
                  )}
                  <Button variant="ghost" size="icon" className="size-7" asChild>
                    <Link
                      to={
                        projectId
                          ? `${AppRoutes.events.detail(event.id)}?projectId=${encodeURIComponent(projectId)}`
                          : AppRoutes.events.detail(event.id)
                      }
                      state={navState}
                    >
                      <ExternalLink className="size-4" />
                      <span className="sr-only">Open in full page</span>
                    </Link>
                  </Button>
                </div>
              </div>
            </SheetHeader>

            {/* Scrollable content */}
            <ScrollArea className="flex-1 min-h-0">
              <div className="space-y-3 p-4">
                {/* Details card */}
                <div className="rounded-[14px] border bg-card p-6 space-y-5">
                  <h3 className="type-body-lg font-medium">Details</h3>
                  <div className="grid grid-cols-2 gap-x-6 gap-y-5">
                    <DetailCell
                      icon={User}
                      label="User"
                      value={
                        event.user ? (
                          <span>{event.user.name || event.user.email}</span>
                        ) : event.attribution === EventAttribution.UNTRACKED ? (
                          <span className="text-muted-foreground">{getEventActorLabel({ attribution: event.attribution })}</span>
                        ) : (
                          <UnattributedLabel author={event.unmatchedAuthor} />
                        )
                      }
                    />
                    <DetailCell
                      icon={Folder}
                      label="Project"
                      value={
                        event.project ? (
                          <Link
                            to={AppRoutes.projects.detail(event.project.id)}
                            className="text-primary hover:underline"
                            onClick={() => onOpenChange(false)}
                          >
                            {event.project.name}
                          </Link>
                        ) : (
                          <span className="text-muted-foreground">None</span>
                        )
                      }
                    />
                    <DetailCell
                      icon={GitIcon}
                      label="Repository"
                      value={(() => {
                        const repo = eventRepositoryDisplay({
                          repository: event.repository,
                          metadata: event.metadata,
                        });
                        if (!repo) return <span className="text-muted-foreground">None</span>;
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
                    <DetailCell
                      icon={Shield}
                      label="Risk Level"
                      value={<RiskBadge level={normalizeRiskLevel(event.riskLevel)} showBackground />}
                    />
                    <DetailCell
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
                    <DetailCell
                      icon={Cpu}
                      label="Model"
                      value={
                        event.model && event.model !== "unknown" ? (
                          <span>{event.model}</span>
                        ) : (
                          <span className="text-muted-foreground">—</span>
                        )
                      }
                    />
                    <DetailCell
                      icon={DollarSign}
                      label="Cost"
                      value={
                        <span>
                          {formatCostOrUnknown(event.costUsd)}
                          {getCostBasisLabel(event.costBasis) && (
                            <span className="block type-caption text-muted-foreground">
                              {getCostBasisLabel(event.costBasis)}
                            </span>
                          )}
                        </span>
                      }
                    />
                    <DetailCell
                      icon={FileText}
                      label="Tokens In"
                      value={<span>{formatTokenCount(event.inputTokens)}</span>}
                    />
                    <DetailCell
                      icon={FileText}
                      label="Tokens Out"
                      value={<span>{formatTokenCount(event.outputTokens)}</span>}
                    />
                    <DetailCell
                      icon={FileText}
                      label="Cache Read Tokens"
                      value={<span className="text-sm">{formatTokenCount(event.cacheReadTokens)}</span>}
                    />
                    <DetailCell
                      icon={FileText}
                      label="Cache Write Tokens"
                      value={<span className="text-sm">{formatTokenCount(event.cacheWriteTokens)}</span>}
                    />
                    {hasUnknownTokens && (
                      <p className="col-span-full type-caption text-muted-foreground">
                        Token counts were not reported for this event.
                      </p>
                    )}
                  </div>
                </div>

                {recentCommit && (
                  <div className="rounded-[14px] border bg-card p-6">
                    <RecentCommitDetail commit={recentCommit} />
                  </div>
                )}

                {/* Content card */}
                <div className="rounded-[14px] border bg-card p-6">
                  {!isOwner ? (
                    <>
                      <h3 className="type-body-lg font-medium mb-4">Content</h3>
                      <p className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">
                        Prompt content is visible to organization owners, project owners and project viewers only.
                      </p>
                    </>
                  ) : (
                    <Tabs defaultValue={isDerivative ? "metadata" : "prompt"}>
                      <div className="flex items-center justify-between mb-4">
                        <h3 className="type-body-lg font-medium">Content</h3>
                        <TabsList className="h-auto border rounded-xl bg-transparent p-1">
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
                          <ContentBlock
                            label="User"
                            content={event.eventText?.userText ?? null}
                            emptyMessage={event.eventText ? "No user text captured" : emptyPromptMessage}
                          />
                          <ContentBlock
                            label="Assistant"
                            content={event.eventText?.assistantText ?? null}
                            emptyMessage={event.eventText ? "No assistant text captured" : emptyPromptMessage}
                          />
                        </TabsContent>
                      )}
                      <TabsContent value="metadata" className="mt-0">
                        <MetadataTable metadata={event.metadata} />
                      </TabsContent>
                    </Tabs>
                  )}
                </div>

                {/* Security findings — owner only */}
                {isOwner && event.securityFindings && event.securityFindings.length > 0 && (
                  <div className="rounded-[14px] border bg-card p-6 space-y-4">
                    <h3 className="type-body-lg font-medium">Security Findings</h3>
                    <div className="space-y-3">
                      {event.securityFindings.map((finding, index) => (
                        <div
                          key={index}
                          className={cn(
                            "rounded-lg border p-3",
                            finding.severity === "critical" && "border-risk-critical/30 bg-risk-critical/10",
                            finding.severity === "high" && "border-risk-high/30 bg-risk-high/10",
                            finding.severity === "medium" && "border-risk-medium/30 bg-risk-medium/10",
                            finding.severity === "low" && "border-risk-low/30 bg-risk-low/10"
                          )}
                        >
                          <div className="flex items-center gap-2">
                            <Badge variant="outline" className="font-mono-display text-[10px] uppercase">
                              {finding.type}
                            </Badge>
                            <Badge
                              variant="outline"
                              className={cn(
                                "font-mono-display text-[10px] uppercase",
                                finding.severity === "critical" && "text-risk-critical",
                                finding.severity === "high" && "text-risk-high",
                                finding.severity === "medium" && "text-risk-medium",
                                finding.severity === "low" && "text-risk-low"
                              )}
                            >
                              {finding.severity}
                            </Badge>
                          </div>
                          <p className="mt-2 text-sm">{finding.description}</p>
                          {finding.location && (
                            <p className="mt-1 font-mono-display type-caption text-muted-foreground">
                              Location: {finding.location.start}-{finding.location.end}
                            </p>
                          )}
                        </div>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            </ScrollArea>
          </>
        )}
      </SheetContent>
    </Sheet>
  );
}

function ContentBlock({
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
