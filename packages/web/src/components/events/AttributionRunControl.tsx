import { useEffect, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Loader2, Play } from "lucide-react";
import { Button } from "@/components/ui/button";
import { queryKeys, useAttributionStatus, useRunAttribution } from "@/hooks/useApi";
import { formatCount, formatTimeAgoLong } from "@/lib/formatters";
import type { AttributionRunStatus } from "@/lib/types";

interface AttributionRunControlProps {
  orgId: string;
}

function lastRunSummary(status: AttributionRunStatus | undefined): string {
  if (!status) return "";
  if (status.status === "queued") return "Queued — starts shortly";
  if (status.status === "running") return "Matching events…";
  if (!status.finished_at) return "Not run yet";

  const when = `Last run ${formatTimeAgoLong(status.finished_at)}`;
  const result = status.last_result;
  if (!result) return when;
  if (result.error) return `${when} · failed`;

  const parts = [`${formatCount(result.correlated)} assigned`];
  if (result.projects_correlated > 0) parts.push(`${formatCount(result.projects_correlated)} projects set`);
  return `${when} · ${parts.join(", ")}`;
}

export function AttributionRunControl({ orgId }: AttributionRunControlProps) {
  const queryClient = useQueryClient();
  const { data: status } = useAttributionStatus(orgId);
  const runAttribution = useRunAttribution(orgId);
  const [now, setNow] = useState(() => Date.now());
  const previousState = useRef(status?.status);

  useEffect(() => {
    const was = previousState.current;
    previousState.current = status?.status;
    if (was && was !== "idle" && status?.status === "idle") {
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unattributed(orgId) });
      queryClient.invalidateQueries({ queryKey: queryKeys.events.unmappedActors(orgId) });
    }
  }, [status?.status, orgId, queryClient]);

  const cooldownEndsAt = status?.cooldown_until ? new Date(status.cooldown_until).getTime() : 0;

  useEffect(() => {
    if (!cooldownEndsAt) return;
    const timer = setTimeout(() => setNow(Date.now()), Math.max(cooldownEndsAt - Date.now(), 0));
    return () => clearTimeout(timer);
  }, [cooldownEndsAt]);

  const inProgress = status?.status === "queued" || status?.status === "running";
  const coolingDown = cooldownEndsAt > now;
  const disabled = !status || inProgress || runAttribution.isPending || coolingDown;

  const summary = lastRunSummary(status);
  const button = (
    <Button
      variant="outline"
      size="sm"
      onClick={() => runAttribution.mutate()}
      disabled={disabled}
      title="Re-runs automatic matching for unassigned events from the last 7 days"
    >
      {inProgress || runAttribution.isPending ? (
        <Loader2 className="mr-2 size-4 animate-spin" />
      ) : (
        <Play className="mr-2 size-4" />
      )}
      Run attribution now
    </Button>
  );

  return (
    <div className="flex flex-col items-start gap-1 sm:items-end">
      {button}
      <p className="type-caption text-muted-foreground" aria-live="polite">
        {summary}
      </p>
    </div>
  );
}
