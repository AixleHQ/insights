import { AlertCircle } from "lucide-react";
import { formatDistanceToNow } from "@/lib/utils";
import { formatCount } from "@/lib/formatters";
import type { ConnectorRejection } from "@/lib/types";

interface RejectionMessage {
  title: string;
  hint?: string;
}

const REJECTION_MESSAGES: Record<string, RejectionMessage> = {
  rotated_token: {
    title: "A client is sending a rotated token",
    hint: "Copy the current token and update the client's OTEL headers.",
  },
  connector_disconnected: {
    title: "A client is sending the token of a disconnected connector",
    hint: "Reconnect the connector or copy a new token.",
  },
  rate_limited: { title: "Rate limit reached, events are being dropped" },
  quota_exceeded: { title: "Monthly event quota reached, events are being dropped" },
  project_role_required: { title: "A sender is not allowed to contribute to its project" },
  payload_too_large: { title: "A chunk was too large" },
  ingest_backlog: {
    title: "The ingest queue is full, chunks are being refused",
    hint: "Flow re-sends them only when it runs with INSIGHTS_RESEND=true.",
  },
};

/** Aixle Flow reasons that carry a detail after the prefix; the detail becomes the hint. */
const PREFIXED_TITLES: ReadonlyArray<readonly [prefix: string, title: string]> = [
  ["chunk_rejected:", "A chunk was refused"],
  ["records_rejected:", "Some records were refused"],
  ["records_dropped_async:", "Some queued records could not be stored"],
];

/** Never throws: unknown reasons fall back to the raw text. */
function rejectionMessage(reason: string): RejectionMessage {
  const known = Object.hasOwn(REJECTION_MESSAGES, reason) ? REJECTION_MESSAGES[reason] : undefined;
  if (known) return known;
  for (const [prefix, title] of PREFIXED_TITLES) {
    if (reason.startsWith(prefix)) {
      const detail = reason.slice(prefix.length).trim();
      return { title, hint: detail || undefined };
    }
  }
  return { title: `Request rejected: ${reason}` };
}

export function ConnectorRejectionPanel({ rejection }: { rejection: ConnectorRejection }) {
  const message = rejectionMessage(String(rejection.reason ?? ""));

  return (
    <div role="alert" className="rounded-md border border-warning/30 bg-warning/5 px-3 py-2 text-xs">
      <div className="flex items-center gap-2 font-medium text-warning">
        <AlertCircle className="size-3 shrink-0" />
        <span>Events rejected: {message.title}</span>
      </div>
      <div className="mt-1 text-muted-foreground">
        {formatCount(rejection.count)} rejected request{rejection.count === 1 ? "" : "s"} · last{" "}
        {formatDistanceToNow(rejection.lastRejectedAt)}
        {message.hint ? ` · ${message.hint}` : ""}
      </div>
    </div>
  );
}
