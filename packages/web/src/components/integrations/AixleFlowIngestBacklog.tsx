import { AlertCircle, Clock } from "lucide-react";
import { formatCount, formatTimeAgoLong } from "@/lib/formatters";
import { hasIngestBacklog } from "@/lib/ingestBacklog";
import type { IngestBacklog } from "@/lib/types";

function plural(n: number, one: string, many: string): string {
  return `${formatCount(n)} ${n === 1 ? one : many}`;
}

/**
 * Aixle Flow ingest inbox of one connection: records accepted and not yet written (async
 * ingest), and batches that failed after every retry. Renders nothing when both are zero.
 */
export function AixleFlowIngestBacklog({ backlog }: { backlog: IngestBacklog | null | undefined }) {
  if (!hasIngestBacklog(backlog)) return null;

  return (
    <div className="space-y-2">
      {backlog.pendingRecords > 0 && (
        <div
          role="status"
          className="flex items-center gap-2 rounded-md border border-border bg-muted/40 px-3 py-2 text-xs text-muted-foreground"
        >
          <Clock className="size-3 shrink-0" aria-hidden="true" />
          <span>
            Queued: {plural(backlog.pendingRecords, "record", "records")} in{" "}
            {plural(backlog.pendingBatches, "batch", "batches")}
            {backlog.oldestPendingAt ? ` · oldest ${formatTimeAgoLong(backlog.oldestPendingAt)}` : ""}
          </span>
        </div>
      )}
      {backlog.failedBatches > 0 && (
        <div role="alert" className="rounded-md border border-warning/30 bg-warning/5 px-3 py-2 text-xs">
          <div className="flex items-center gap-2 font-medium text-warning">
            <AlertCircle className="size-3 shrink-0" aria-hidden="true" />
            <span>{plural(backlog.failedBatches, "batch", "batches")} failed after every retry</span>
          </div>
          <div className="mt-1 text-muted-foreground">
            Kept 7 days for a manual retry
            {backlog.lastError ? ` · last error ${backlog.lastError}` : ""}
          </div>
        </div>
      )}
    </div>
  );
}
