import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Skeleton } from "@/components/ui/skeleton";
import { ErrorState } from "@/components/ui/error-state";
import { formatCost, formatTokens, formatCount } from "@/lib/formatters";
import { getEventTypeMeta } from "@/lib/event-types";
import { cn } from "@/lib/utils";
import type { ToolEventTypeStat } from "@/lib/types";

const HEAD_CLASS = "type-caption text-muted-foreground font-normal";

interface ToolEventTypesTableProps {
  eventTypes: ToolEventTypeStat[];
  isLoading: boolean;
  isError?: boolean;
  onRetry?: () => void;
}

function SkeletonRow() {
  return (
    <TableRow>
      <TableCell><Skeleton className="h-4 w-20" /></TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-12 ml-auto" /></TableCell>
      <TableCell className="hidden sm:table-cell text-right"><Skeleton className="h-4 w-16 ml-auto" /></TableCell>
      <TableCell className="hidden sm:table-cell text-right"><Skeleton className="h-4 w-16 ml-auto" /></TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-14 ml-auto" /></TableCell>
    </TableRow>
  );
}

export function ToolEventTypesTable({ eventTypes, isLoading, isError, onRetry }: ToolEventTypesTableProps) {
  return (
    <div>
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead className={HEAD_CLASS}>Type</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Events</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden sm:table-cell text-right")}>Tokens In</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden sm:table-cell text-right")}>Tokens Out</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Cost</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {isError ? (
            <TableRow>
              <TableCell colSpan={5} className="h-24">
                <ErrorState
                  compact
                  title="Could not load event types"
                  description="Something went wrong fetching the data."
                  onRetry={onRetry}
                />
              </TableCell>
            </TableRow>
          ) : isLoading ? (
            Array.from({ length: 4 }).map((_, i) => <SkeletonRow key={i} />)
          ) : eventTypes.length === 0 ? (
            <TableRow>
              <TableCell colSpan={5} className="h-24 text-center text-sm text-muted-foreground">
                No event type data for this period.
              </TableCell>
            </TableRow>
          ) : (
            eventTypes.filter((row) => row.eventCount > 0).map((row) => {
              const meta = getEventTypeMeta(row.name);

              return (
                <TableRow key={row.name}>
                  <TableCell className="font-medium">{meta.label}</TableCell>
                  <TableCell className="text-right font-mono text-sm text-muted-foreground">
                    {formatCount(row.eventCount)}
                  </TableCell>
                  <TableCell className="hidden sm:table-cell text-right font-mono text-sm text-muted-foreground">
                    {formatTokens(row.tokensIn)}
                  </TableCell>
                  <TableCell className="hidden sm:table-cell text-right font-mono text-sm text-muted-foreground">
                    {formatTokens(row.tokensOut)}
                  </TableCell>
                  <TableCell className="text-right font-mono text-sm text-muted-foreground">
                    {formatCost(row.costUsd)}
                  </TableCell>
                </TableRow>
              );
            })
          )}
        </TableBody>
      </Table>
    </div>
  );
}
