import { Users, AlertTriangle } from "lucide-react";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Skeleton } from "@/components/ui/skeleton";
import { EmptyState } from "@/components/ui/empty-state";
import { formatMediumUsDate } from "@/lib/formatters";
import { cn } from "@/lib/utils";
import { useSeatTimeline } from "@/hooks/useApi";
import type { SeatsByTier } from "@/lib/types";

const TIER_LABELS: Record<string, string> = {
  premium: "Premium",
  standard: "Standard",
  untiered: "Seats",
};

// "28 Premium · 115 Standard" — omits tiers with no seats. Returns "" when there is
// nothing to break down beyond a single untiered bucket.
function formatTierBreakdown(byTier: SeatsByTier | undefined): string {
  if (!byTier) return "";
  const parts = Object.entries(byTier)
    .filter(([tier, seats]) => seats && (tier === "premium" || tier === "standard"))
    .map(([tier, seats]) => `${seats} ${TIER_LABELS[tier]}`);
  return parts.join(" · ");
}

// Reconstructs the org's seat count over time from parsed invoices (subscription
// anchors set the absolute count, prorations apply a delta). The API self-checks
// the walk; an inconsistent history means invoices are missing between anchors.
export function SeatTimelinePanel({ orgId }: { orgId: string }) {
  const { data: timeline, isLoading } = useSeatTimeline(orgId);

  if (isLoading) {
    return (
      <div className="space-y-2 p-4">
        <Skeleton className="h-4 w-40" />
        <Skeleton className="h-4 w-full" />
      </div>
    );
  }

  if (!timeline || timeline.entries.length === 0) {
    return (
      <EmptyState
        icon={<Users className="size-5 text-muted-foreground" />}
        title="No seat history yet"
        description="Seat changes appear here once subscription or seat-proration invoices are parsed."
      />
    );
  }

  const totalBreakdown = formatTierBreakdown(timeline.finalSeatsByTier);

  return (
    <div className="space-y-3">
      <div className="flex items-center justify-between">
        <div>
          <p className="text-sm font-medium">
            Current seats: {timeline.finalSeats}
            {totalBreakdown && (
              <span className="ml-1.5 font-normal text-muted-foreground">
                ({totalBreakdown})
              </span>
            )}
          </p>
          <p className="text-xs text-muted-foreground">
            Reconstructed from {timeline.entries.length} billing event
            {timeline.entries.length === 1 ? "" : "s"}.
          </p>
        </div>
        {!timeline.consistent && (
          <span className="flex items-center gap-1.5 text-xs text-warning">
            <AlertTriangle className="size-3.5" />
            History gap detected
          </span>
        )}
      </div>

      <Table>
        <TableHeader>
          <TableRow>
            <TableHead>Date</TableHead>
            <TableHead>Event</TableHead>
            <TableHead className="text-right">Change</TableHead>
            <TableHead className="text-right">Seats</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {timeline.entries.map((entry) => {
            const breakdown = formatTierBreakdown(entry.seatsAfterByTier);
            return (
              <TableRow
                key={entry.invoiceId}
                className={cn(!entry.consistent && "bg-warning/5")}
              >
                <TableCell className="text-xs text-muted-foreground">
                  {formatMediumUsDate(entry.receivedAt)}
                </TableCell>
                <TableCell>
                  {entry.kind === "subscription" ? "Subscription anchor" : "Seat change"}
                </TableCell>
                <TableCell className="text-right tabular-nums">
                  {entry.kind === "subscription"
                    ? "set"
                    : `${entry.delta >= 0 ? "+" : ""}${entry.delta}`}
                </TableCell>
                <TableCell className="text-right font-medium tabular-nums">
                  {entry.seatsAfter}
                  {breakdown && (
                    <span className="ml-1.5 text-xs font-normal text-muted-foreground">
                      ({breakdown})
                    </span>
                  )}
                </TableCell>
              </TableRow>
            );
          })}
        </TableBody>
      </Table>
    </div>
  );
}
