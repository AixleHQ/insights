import { formatTimeAgoLong } from "@/lib/formatters";
import type { MyToolStatus } from "@/lib/types";

/** A tool counts as "Sending" while its latest event is at most this old (also when future-dated). */
export const SENDING_THRESHOLD_MS = 5 * 60 * 1000;

export type ToolStatusKind = "not_set_up" | "waiting" | "sending" | "last_event";

export interface ToolStatusView {
  kind: ToolStatusKind;
  label: string;
}

/**
 * Status shown for one tool row.
 * - no events, no account row → Not set up
 * - no events, account row → Waiting for first event
 * - latest event ≤ 5 min ago (clock skew included) → Sending
 * - otherwise → Last event <relative age>
 */
export function toolStatus(
  lastEventAt: MyToolStatus["lastEventAt"],
  accountState: MyToolStatus["accountState"],
  now: number = Date.now(),
): ToolStatusView {
  const at = lastEventAt ? new Date(lastEventAt).getTime() : NaN;
  if (!Number.isFinite(at)) {
    return accountState
      ? { kind: "waiting", label: "Waiting for first event" }
      : { kind: "not_set_up", label: "Not set up" };
  }
  if (now - at <= SENDING_THRESHOLD_MS) return { kind: "sending", label: "Sending" };
  return { kind: "last_event", label: `Last event ${formatTimeAgoLong(lastEventAt)}` };
}
