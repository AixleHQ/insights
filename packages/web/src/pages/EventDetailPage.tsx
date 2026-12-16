import { useMemo } from "react";
import { useParams, useLocation, useSearchParams } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";
import { useEvent } from "@/hooks/useApi";
import { useOrgNavGuard } from "@/hooks/useOrgNavGuard";
import { EventDetail, type EventDetailData } from "@/components/events";
import type { EventsNavState } from "@/pages/Events";

export function EventDetailPage() {
  const { id } = useParams<{ id: string }>();
  const { currentOrg } = useOrg();
  const { state } = useLocation();
  useOrgNavGuard("/events");

  // AIX-861: opened from a project's Events drawer, the page keeps that
  // project scope so a non-contributor author stays Unattributed.
  const [searchParams] = useSearchParams();
  const projectId = searchParams.get("projectId") || undefined;

  const { data: apiEvent, isLoading } = useEvent(currentOrg?.id || "", id || "", projectId);

  const navState: EventsNavState | undefined =
    state && typeof state === "object" && "eventIds" in state
      ? (state as EventsNavState)
      : undefined;

  const event: EventDetailData | null = useMemo(() => {
    if (!apiEvent) return null;

    return {
      id: apiEvent.id,
      tool_name: apiEvent.toolName,
      event_type: apiEvent.eventType,
      model: apiEvent.model,
      risk_level: apiEvent.riskLevel,
      cost_usd: apiEvent.costUsd,
      cost_basis: apiEvent.costBasis,
      attribution: apiEvent.attribution,
      ingest_channel: apiEvent.ingestChannel,
      input_tokens: apiEvent.inputTokens,
      output_tokens: apiEvent.outputTokens,
      cache_read_tokens: apiEvent.cacheReadTokens,
      cache_write_tokens: apiEvent.cacheWriteTokens,
      token_count:
        apiEvent.tokensTotal ??
        (apiEvent.inputTokens || 0) + (apiEvent.outputTokens || 0),
      created_at: apiEvent.occurredAt || apiEvent.createdAt,
      unmatched_author: apiEvent.unmatchedAuthor ?? null,
      user: apiEvent.user
        ? {
            id: apiEvent.user.id,
            email: apiEvent.user.email,
            name: apiEvent.user.name || undefined,
          }
        : undefined,
      project: apiEvent.project
        ? {
            id: apiEvent.project.id,
            name: apiEvent.project.name,
          }
        : undefined,
      repository: apiEvent.repository
        ? {
            name: apiEvent.repository.name,
            fullName: apiEvent.repository.fullName,
            url: apiEvent.repository.url,
          }
        : null,
      // eventText is owner-only (key absent for members) and may be null when no
      // captured text exists. Preserve the distinction: undefined => non-owner gate,
      // null => owner but capture off / no row.
      event_text:
        apiEvent.eventText === undefined
          ? undefined
          : apiEvent.eventText
            ? {
                user_text: apiEvent.eventText.userText,
                assistant_text: apiEvent.eventText.assistantText,
                sanitized_at: apiEvent.eventText.sanitizedAt,
              }
            : null,
      metadata: apiEvent.metadata,
    };
  }, [apiEvent]);

  return <EventDetail event={event} isLoading={isLoading} navState={navState} />;
}
