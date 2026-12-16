import type { DashboardPeriod } from "@/lib/types";
import { getDashboardTimezone } from "./display-timezone";

export function formatCost(n: number | string | null | undefined): string {
  if (n == null) return "—";
  const num = typeof n === "number" ? n : Number(n);
  if (!Number.isFinite(num)) return "—";
  if (num === 0) return "$0.00";
  const abs = Math.abs(num);
  if (abs < 0.001) return `$${num.toFixed(6)}`;
  if (abs < 0.01) return `$${num.toFixed(4)}`;
  return new Intl.NumberFormat("en-US", {
    style: "currency",
    currency: "USD",
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(num);
}

/** Unknown cost (NULL) reads "—", never "$0.00" (Aixle Flow rows may carry no cost). */
export function formatCostOrUnknown(n: number | string | null | undefined): string {
  if (n == null || n === "") return "—";
  return formatCost(n);
}

export function formatCount(n: number): string {
  return new Intl.NumberFormat("en-US").format(n);
}

/** Prompt-quality score with max (e.g. 7.4 → "7.4/10"). */
export function formatScore(n: number | null | undefined, max = 10): string {
  if (n == null || !Number.isFinite(n)) return "—";
  return `${formatScoreValue(n)}/${max}`;
}

export function formatTokens(n: number): string {
  if (n >= 1_000_000) return `${(n / 1_000_000).toFixed(1)}M`;
  if (n >= 1_000) return `${(n / 1_000).toFixed(1)}K`;
  return String(n);
}

/** Unknown token count (NULL) reads "—", never "null" or "0"; a known zero stays "0". */
export function formatTokenCount(n: number | null | undefined): string {
  if (n == null || !Number.isFinite(n)) return "—";
  return formatTokens(n);
}

/**
 * "YYYY-MM" (API month bucket) -> "Oct", or "Oct 26" when `withYear`. Built from the string parts
 * and formatted in UTC so negative-offset zones never shift a month back. Invalid -> "—".
 */
export function formatMonthLabel(month: string | null | undefined, withYear = false): string {
  const m = /^(\d{4})-(\d{2})$/.exec(month ?? "");
  if (!m) return "—";
  const monthIndex = Number(m[2]) - 1;
  if (monthIndex < 0 || monthIndex > 11) return "—";
  const d = new Date(Date.UTC(Number(m[1]), monthIndex, 1));
  return d.toLocaleDateString("en-US", {
    month: "short",
    ...(withYear ? { year: "2-digit" as const } : {}),
    timeZone: "UTC",
  });
}

export function formatPercentage(n: number | null | undefined): string {
  if (n == null || !Number.isFinite(n)) return "—";
  return `${(n * 100).toFixed(1)}%`;
}

// For already-computed percentage values (e.g. 12.3 → "12.3%").
// Distinct from formatPercentage which expects a fraction (0.123 → "12.3%").
export function formatPercent(n: number, decimals = 1): string {
  return `${n.toFixed(decimals)}%`;
}

// Signed whole-percent delta for calibration columns (e.g. -16.5 → "-17%", 8 → "+8%", 0 → "0%").
export function formatSignedPercent(n: number): string {
  const r = Math.sign(n) * Math.round(Math.abs(n));
  if (r === 0) return "0%";
  return `${r > 0 ? "+" : "-"}${Math.abs(r)}%`;
}

// Signed one-decimal percent delta (e.g. -16.47 → "-16.5%", 3.2 → "+3.2%", 0 → "0.0%").
export function formatDeltaPercent(n: number): string {
  const s = formatPercent(n);
  return n > 0 && s !== "0.0%" ? `+${s}` : s === "-0.0%" ? "0.0%" : s;
}

// For AI contribution percentages from Cursor recentCommit metadata.
// Omits decimals when the value is a whole number (60 → "60%", 66.67 → "66.67%").
export function formatAiPercentage(value: number): string {
  const decimals = value % 1 === 0 ? 0 : 2;
  return `${value.toFixed(decimals)}%`;
}

export function periodLabel(p: DashboardPeriod): string {
  if (p.type === "all_time") return "All time";
  const [y, m] = p.value.split("-");
  return new Date(Number(y), Number(m) - 1).toLocaleDateString("en-US", {
    month: "long",
    year: "numeric",
  });
}

export function formatPerMillion(n: number | null): string {
  if (n === null || n === undefined) return "—";
  return `$${n.toFixed(2)}`;
}

/** Sync duration from milliseconds to seconds (e.g. 1420 → "1.4s"). */
export function formatSyncDuration(ms: number | null | undefined): string {
  if (ms == null || !Number.isFinite(ms)) return "—";
  return `${(ms / 1000).toFixed(1)}s`;
}

// Budget is stored in cents; display it as USD via formatCost. Null → em dash.
export function formatCostFromCents(cents: number | null | undefined): string {
  if (cents == null) return "—";
  return formatCost(cents / 100);
}

// Parses a dollars input (e.g. "150" or "150.50") into integer cents, or null
// when the field is cleared. Returns undefined for unparseable input so callers
// can reject it without silently coercing to 0.
export function parseDollarsToCents(value: string): number | null | undefined {
  const trimmed = value.trim();
  if (trimmed === "") return null;
  const num = Number(trimmed);
  if (!Number.isFinite(num) || num < 0) return undefined;
  return Math.round(num * 100);
}

export function truncateModelName(name: string): string {
  return name.length > 30 ? `${name.slice(0, 30)}…` : name;
}

/** Prompt-quality score display (e.g. 7.4 → "7.4", 5 → "5"). */
export function formatScoreValue(n: number | null | undefined): string {
  if (n == null || !Number.isFinite(n)) return "—";
  return n % 1 === 0 ? n.toFixed(0) : n.toFixed(1);
}

export function formatPromptScore(score: number): string {
  return `${formatScoreValue(score)}/10`;
}

export function formatFileSize(bytes: number | null | undefined): string {
  if (bytes == null) return "—";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

const US_DATETIME_DISPLAY: Intl.DateTimeFormatOptions = {
  dateStyle: "medium",
  timeStyle: "short",
};

const US_LONG_DATE: Intl.DateTimeFormatOptions = {
  month: "long",
  day: "numeric",
  year: "numeric",
};

const US_MEDIUM_DATE: Intl.DateTimeFormatOptions = {
  month: "short",
  day: "numeric",
  year: "numeric",
};

/** Connectors whose sync jobs bucket occurred_at to calendar-day UTC midnight. */
export const DAY_GRANULARITY_TOOL_NAMES = new Set<string>([
  "github_copilot", // packages/api/app/jobs/github_copilot_sync_job.rb
]);

/** True when the event should show a calendar date instead of relative time.
 *  Relies solely on the allowlist — new day-granularity connectors must be added
 *  to DAY_GRANULARITY_TOOL_NAMES when their sync job is introduced. */
export function isDayGranularityEvent(
  toolName: string | undefined,
  _occurredAtIso?: string | null
): boolean {
  return !!(toolName && DAY_GRANULARITY_TOOL_NAMES.has(toolName));
}

/** Calendar date for day-granularity events (e.g. "Jun 22, 2026").
 *  Stamps are UTC midnight for a UTC civil day (AIX-705); label that UTC date
 *  so Copilot days do not shift in negative-offset org zones. */
export function formatEventDate(iso: string | null | undefined): string {
  if (iso == null || String(iso).trim() === "") return "—";
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return "—";
  return d.toLocaleDateString("en-US", { ...US_MEDIUM_DATE, timeZone: "UTC" });
}

/** ISO (or parseable) timestamp for tables; en-US; invalid → em dash.
 *  Rendered in the dashboard (organization) timezone, the same zone as the `tz`
 *  sent to the API and the date-bucket labels (formatBucketDate), so one table
 *  never mixes zones. Day-granularity events use formatEventDate instead. */
export function formatDateTime(iso: string | null | undefined): string {
  if (iso == null || String(iso).trim() === "") return "—";
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return "—";
  return d.toLocaleString("en-US", { ...US_DATETIME_DISPLAY, timeZone: getDashboardTimezone() });
}

/** Calendar date only (e.g. invitation expiry fallback); invalid Date → em dash. */
export function formatLongUsDate(date: Date): string {
  if (!Number.isFinite(date.getTime())) return "—";
  return date.toLocaleDateString("en-US", US_LONG_DATE);
}

/** Medium calendar date (e.g. member join date "Mar 15, 2024"). */
export function formatMediumUsDate(iso: string | Date | null | undefined): string {
  if (iso == null || (typeof iso === "string" && iso.trim() === "")) return "—";
  const d = typeof iso === "string" ? new Date(iso) : iso;
  if (!Number.isFinite(d.getTime())) return "—";
  return d.toLocaleDateString("en-US", US_MEDIUM_DATE);
}

/** Long-form relative time for member invitation rows (Figma: "2 hours ago"). */
export function formatTimeAgoLong(iso: string | Date | null | undefined): string {
  if (iso == null || (typeof iso === "string" && iso.trim() === "")) return "—";
  const d = typeof iso === "string" ? new Date(iso) : iso;
  if (!Number.isFinite(d.getTime())) return "—";

  const diffMs = Date.now() - d.getTime();
  if (diffMs < 0) return "just now";

  const diffSec = Math.floor(diffMs / 1000);
  const diffMin = Math.floor(diffSec / 60);
  const diffHour = Math.floor(diffMin / 60);
  const diffDay = Math.floor(diffHour / 24);

  if (diffSec < 60) return "just now";
  if (diffMin < 60) return diffMin === 1 ? "1 minute ago" : `${diffMin} minutes ago`;
  if (diffHour < 24) return diffHour === 1 ? "1 hour ago" : `${diffHour} hours ago`;
  return diffDay === 1 ? "1 day ago" : `${diffDay} days ago`;
}

/** Remaining time as m:ss for a countdown (e.g. "14:05"); negative/invalid → "0:00". */
export function formatCountdown(remainingMs: number): string {
  if (!Number.isFinite(remainingMs) || remainingMs <= 0) return "0:00";
  const totalSec = Math.ceil(remainingMs / 1000);
  const minutes = Math.floor(totalSec / 60);
  const seconds = totalSec % 60;
  return `${minutes}:${seconds < 10 ? "0" : ""}${seconds}`;
}

// Event attribution — classifies who performed an event.
// The backend serializer sets `attribution` on each event; this maps it to a display label.
export const EventAttribution = {
  USER: "user",
  ORGANIZATION: "organization",
  POOLED: "pooled",
  SERVICE: "service",
  // AIX-861: author is not a contributor of the project being viewed.
  UNATTRIBUTED: "unattributed",
  // US 45: an Aixle Flow row with no matched person.
  UNTRACKED: "untracked",
  UNKNOWN: "unknown",
} as const;

export type EventAttributionType = (typeof EventAttribution)[keyof typeof EventAttribution];

const ATTRIBUTION_LABELS: Record<EventAttributionType, string> = {
  [EventAttribution.USER]: "User",
  [EventAttribution.ORGANIZATION]: "Organization",
  [EventAttribution.POOLED]: "Pooled",
  [EventAttribution.SERVICE]: "Service",
  [EventAttribution.UNATTRIBUTED]: "Unattributed",
  [EventAttribution.UNTRACKED]: "Untracked",
  [EventAttribution.UNKNOWN]: "-",
};

export function getEventActorLabel(event: {
  user?: { email?: string } | null;
  attribution?: string;
}): string {
  if (event.user?.email) return event.user.email;
  const key = (event.attribution || "unknown") as EventAttributionType;
  return ATTRIBUTION_LABELS[key] || ATTRIBUTION_LABELS[EventAttribution.UNKNOWN];
}

// Cost basis of an Aixle Flow figure (US 12). `unknown` basis is priced by Insights, so
// aggregates fold it into "estimated".
export const COST_BASIS_LABELS = {
  reported: "Reported",
  estimated: "Estimated",
  credit_based: "Credit-based",
} as const;

export type CostBasis = keyof typeof COST_BASIS_LABELS;

export function getCostBasisLabel(basis: string | null | undefined): string | null {
  return basis && basis in COST_BASIS_LABELS ? COST_BASIS_LABELS[basis as CostBasis] : null;
}

export interface PartnerCostByBasis {
  reported: number;
  estimated: number;
  credit_based: number;
  unknown: number;
}

/**
 * Aixle Flow cost split for a caption: `Reported $a · Estimated $b · Credit-based $c`.
 * `unknown` is added to Estimated; parts with a 0 amount are omitted.
 */
export function formatCostBasisBreakdown(byBasis: Partial<PartnerCostByBasis> | null | undefined): string[] {
  if (!byBasis) return [];
  const parts: Array<[string, number]> = [
    [COST_BASIS_LABELS.reported, byBasis.reported ?? 0],
    [COST_BASIS_LABELS.estimated, (byBasis.estimated ?? 0) + (byBasis.unknown ?? 0)],
    [COST_BASIS_LABELS.credit_based, byBasis.credit_based ?? 0],
  ];
  return parts.filter(([, amount]) => amount > 0).map(([label, amount]) => `${label} ${formatCost(amount)}`);
}
