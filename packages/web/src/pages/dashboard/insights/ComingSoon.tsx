import { cn } from "@/lib/utils";

// Placeholder for prototype-parity columns/blocks that have no backend source yet
// (HARD gaps C1/C2/C4 — PRs, Lines, seat split, per-model request/token splits). Renders an
// honest em-dash marker (spec §2.6 rule 1: "—", never 0 or a fabricated number). The tooltip
// explains it's pending an ingest change. See WAL-insights-to-dashboard.md §3.
export function ComingSoon({ className }: { className?: string }) {
  return (
    <span
      className={cn("type-caption text-muted-foreground/60", className)}
      title="Coming soon — needs an ingest change before this can show a real number"
    >
      —
    </span>
  );
}
