import { Info } from "lucide-react";
import { formatCount, formatTimeAgoLong } from "@/lib/formatters";
import type { ConnectorSkipped } from "@/lib/types";

const PREFIXES: ReadonlyArray<readonly [prefix: string, title: string]> = [
  ["unsupported_runtime:", "Records from a runtime Insights does not read yet"],
  ["unsupported_format:", "Records in a format Insights does not read yet"],
];

function skippedTitle(reason: string): { title: string; detail?: string } {
  for (const [prefix, title] of PREFIXES) {
    if (reason.startsWith(prefix)) {
      const detail = reason.slice(prefix.length).trim();
      return { title, detail: detail || undefined };
    }
  }
  return { title: `Records not stored: ${reason}` };
}

/**
 * Aixle Flow records Insights accepted but could not read (FLOW-358): answered 200 and not
 * stored, so they are lost for this connection. Renders nothing when there are none.
 */
export function AixleFlowSkippedRecords({ skipped }: { skipped: ConnectorSkipped | null | undefined }) {
  if (!skipped || skipped.count <= 0) return null;

  const { title, detail } = skippedTitle(String(skipped.reason ?? ""));

  return (
    <div
      role="status"
      className="rounded-md border border-border bg-muted/40 px-3 py-2 text-xs text-muted-foreground"
    >
      <div className="flex items-center gap-2 font-medium">
        <Info className="size-3 shrink-0" aria-hidden="true" />
        <span>{title}</span>
      </div>
      <div className="mt-1">
        {formatCount(skipped.count)} record{skipped.count === 1 ? "" : "s"} not stored
        {detail ? ` · ${detail}` : ""} · last {formatTimeAgoLong(skipped.lastSkippedAt)}
      </div>
    </div>
  );
}
