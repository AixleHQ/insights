import { formatCount } from "@/lib/formatters";

// Changed-line count with a partial-coverage affordance (AIX-781). A row or bucket with
// commits whose line stats are not measured yet (lines_partial: budget exhausted or stats call
// failed) is prefixed "~" with a tooltip: the figure is a floor, not the exact total. That holds
// for a partial 0 too ("~0"), so a row whose commits all ran past the budget is never shown as
// "no lines". Count-only via formatCount; no $-per-line is ever derived.
export function ChangedLinesCell({ value, partial }: { value: number; partial: boolean }) {
  if (!partial) return <>{value > 0 ? formatCount(value) : "—"}</>;
  return (
    <span
      className="cursor-help border-b border-dotted border-muted-foreground/50"
      title="Partial — some commits exceeded the per-repo stats budget, so this is a lower bound."
    >
      ~{formatCount(Math.max(value, 0))}
    </span>
  );
}
