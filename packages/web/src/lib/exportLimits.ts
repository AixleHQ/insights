import { formatCount } from "@/lib/formatters";

// The row cap is configured on the server (EXPORT_MAX_ROWS, default 25,000; AIX-847) and
// enforced there. The summary endpoint reports it as `exportMaxRows`; until that loads we
// fall back to a generic hint (a 422 response also carries the effective limit).
export function exportLimitHint(maxRows?: number | null): string {
  const limit = maxRows ? `${formatCount(maxRows)} events` : "a limited number of events";
  return `Exports are limited to ${limit}. Apply filters or narrow the date range.`;
}
