import { Link } from "react-router-dom";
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
import { cn } from "@/lib/utils";
import { AppRoutes } from "@/lib/routes";
import type { ToolUserStat } from "@/lib/types";

const HEAD_CLASS = "type-caption text-muted-foreground font-normal";

interface ToolUsersTableProps {
  users: ToolUserStat[];
  isLoading: boolean;
  isError?: boolean;
  onRetry?: () => void;
}

function SkeletonRow() {
  return (
    <TableRow>
      <TableCell>
        <Skeleton className="h-4 w-28" />
      </TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-12 ml-auto" /></TableCell>
      <TableCell className="hidden sm:table-cell text-right"><Skeleton className="h-4 w-16 ml-auto" /></TableCell>
      <TableCell className="text-right"><Skeleton className="h-4 w-14 ml-auto" /></TableCell>
    </TableRow>
  );
}

export function ToolUsersTable({
  users,
  isLoading,
  isError,
  onRetry,
}: ToolUsersTableProps) {
  return (
    <div>
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead className={HEAD_CLASS}>User</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Events</TableHead>
            <TableHead className={cn(HEAD_CLASS, "hidden sm:table-cell text-right")}>Total Tokens</TableHead>
            <TableHead className={cn(HEAD_CLASS, "text-right")}>Cost</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {isError ? (
            <TableRow>
              <TableCell colSpan={4} className="h-24">
                <ErrorState
                  compact
                  title="Could not load users"
                  description="Something went wrong fetching the data."
                  onRetry={onRetry}
                />
              </TableCell>
            </TableRow>
          ) : isLoading ? (
            Array.from({ length: 5 }).map((_, i) => <SkeletonRow key={i} />)
          ) : users.length === 0 ? (
            <TableRow>
              <TableCell colSpan={4} className="h-24 text-center text-sm text-muted-foreground">
                No user data for this period.
              </TableCell>
            </TableRow>
          ) : (
            users.map((user) => (
              <TableRow key={user.userId}>
                <TableCell>
                  <Link
                    to={AppRoutes.members.detail(user.userId)}
                    className="font-medium hover:underline"
                  >
                    {user.name}
                  </Link>
                </TableCell>
                <TableCell className="text-right font-mono text-sm text-muted-foreground">
                  {formatCount(user.eventCount)}
                </TableCell>
                <TableCell className="hidden sm:table-cell text-right font-mono text-sm text-muted-foreground">
                  {formatTokens(user.totalTokens)}
                </TableCell>
                <TableCell className="text-right font-mono text-sm text-muted-foreground">
                  {formatCost(user.costUsd)}
                </TableCell>
              </TableRow>
            ))
          )}
        </TableBody>
      </Table>
    </div>
  );
}
