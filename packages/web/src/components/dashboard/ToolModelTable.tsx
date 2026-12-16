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
import type { ToolModelStat } from "@/lib/types";
import { formatCost, formatTokens, formatPerMillion, formatCount } from "@/lib/formatters";
import { cn } from "@/lib/utils";
import { getModelDisplayName } from "@/lib/model-names";

interface ToolModelTableProps {
  models: ToolModelStat[];
  isLoading: boolean;
  isError?: boolean;
  onRetry?: () => void;
}

const HEAD_CLASS = "type-caption text-muted-foreground font-normal";

function modelLabel(model: ToolModelStat): string {
  return getModelDisplayName(model.name, model.displayName);
}

function SkeletonRow() {
  return (
    <TableRow>
      <TableCell><Skeleton className="h-4 w-32" /></TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-12 ml-auto" /></TableCell>
      <TableCell className="hidden md:table-cell text-right"><Skeleton className="h-4 w-16 ml-auto" /></TableCell>
      <TableCell className="hidden md:table-cell text-right"><Skeleton className="h-4 w-16 ml-auto" /></TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-14 ml-auto" /></TableCell>
      <TableCell className="hidden lg:table-cell text-right"><Skeleton className="h-4 w-12 ml-auto" /></TableCell>
      <TableCell className="hidden lg:table-cell text-right"><Skeleton className="h-4 w-12 ml-auto" /></TableCell>
    </TableRow>
  );
}

export function ToolModelTable({ models, isLoading, isError, onRetry }: ToolModelTableProps) {
  return (
    <div>
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead className={HEAD_CLASS}>Model</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Requests</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden md:table-cell text-right")}>Tokens In</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden md:table-cell text-right")}>Tokens Out</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Cost</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden lg:table-cell text-right")}>$/M input</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden lg:table-cell text-right")}>$/M output</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {isError ? (
            <TableRow>
              <TableCell colSpan={7} className="h-24">
                <ErrorState
                  compact
                  title="Could not load models"
                  description="Something went wrong fetching the data."
                  onRetry={onRetry}
                />
              </TableCell>
            </TableRow>
          ) : isLoading ? (
            Array.from({ length: 4 }).map((_, i) => <SkeletonRow key={i} />)
          ) : models.length === 0 ? (
            <TableRow>
              <TableCell colSpan={7} className="h-24 text-center text-sm text-muted-foreground">
                No model data for this period.
              </TableCell>
            </TableRow>
          ) : (
            models.map((row) => (
              <TableRow key={row.name}>
                <TableCell className="type-body font-medium font-mono">{modelLabel(row)}</TableCell>
                <TableCell className="text-right type-body font-mono text-muted-foreground">
                  {formatCount(row.eventCount)}
                </TableCell>
                <TableCell className="hidden md:table-cell text-right type-body font-mono text-muted-foreground">
                  {formatTokens(row.tokensIn)}
                </TableCell>
                <TableCell className="hidden md:table-cell text-right type-body font-mono text-muted-foreground">
                  {formatTokens(row.tokensOut)}
                </TableCell>
                <TableCell className="text-right type-body font-mono text-muted-foreground">
                  {formatCost(row.costUsd)}
                </TableCell>
                <TableCell className="hidden lg:table-cell text-right type-body font-mono text-muted-foreground">
                  {formatPerMillion(row.price_per_million_input)}
                </TableCell>
                <TableCell className="hidden lg:table-cell text-right type-body font-mono text-muted-foreground">
                  {formatPerMillion(row.price_per_million_output)}
                </TableCell>
              </TableRow>
            ))
          )}
        </TableBody>
      </Table>
    </div>
  );
}
