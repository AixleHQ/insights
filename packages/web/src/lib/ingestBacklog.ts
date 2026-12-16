import type { IngestBacklog } from "@/lib/types";

/** True when an Aixle Flow ingest backlog has anything worth showing (records waiting or failed batches). */
export function hasIngestBacklog(backlog: IngestBacklog | null | undefined): backlog is IngestBacklog {
  return !!backlog && (backlog.pendingRecords > 0 || backlog.failedBatches > 0);
}
