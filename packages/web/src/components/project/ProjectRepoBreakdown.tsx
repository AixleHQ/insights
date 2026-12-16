import { GitBranch } from "lucide-react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Table,
  TableBody,
  TableCell,
  TableFooter,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { formatCost, formatCount, formatTokens } from "@/lib/formatters";
import { formatDistanceToNow } from "@/lib/utils";
import type { ProjectRepositoryStat } from "@/hooks/useApi";

interface ProjectRepoBreakdownProps {
  stats: ProjectRepositoryStat[] | undefined;
  /** Server-computed totals over primary repositories only. */
  totals?: { eventCount: number; tokensTotal: number; costUsd: number };
  isLoading?: boolean;
  className?: string;
}

function repoLabel(stat: ProjectRepositoryStat): string {
  return stat.fullName || stat.name || stat.gitRemoteUrl || "Unknown repository";
}

export function ProjectRepoBreakdown({ stats, totals, isLoading, className }: ProjectRepoBreakdownProps) {
  if (isLoading) {
    return (
      <Card className={className}>
        <CardHeader className="pb-3">
          <div className="flex items-center gap-2">
            <GitBranch className="size-4 text-muted-foreground" />
            <CardTitle className="text-base">Usage by Repository</CardTitle>
          </div>
          <CardDescription>Loading repository usage...</CardDescription>
        </CardHeader>
        <CardContent>
          <div className="space-y-2">
            {Array.from({ length: 3 }).map((_, i) => (
              <Skeleton key={i} className="h-10" />
            ))}
          </div>
        </CardContent>
      </Card>
    );
  }

  const rows = stats ?? [];

  return (
    <Card className={className}>
      <CardHeader className="pb-3">
        <div className="flex items-center gap-2">
          <GitBranch className="size-4 text-muted-foreground" />
          <CardTitle className="text-base">Usage by Repository</CardTitle>
        </div>
        <CardDescription>Token spend and activity per linked repository</CardDescription>
      </CardHeader>
      <CardContent>
        {rows.length > 0 ? (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Repository</TableHead>
                <TableHead className="text-right">Events</TableHead>
                <TableHead className="text-right">Tokens</TableHead>
                <TableHead className="text-right">Cost</TableHead>
                <TableHead className="text-right">Last event</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((stat) => (
                <TableRow key={stat.repositoryId}>
                  <TableCell className="max-w-[16rem] truncate font-medium" title={repoLabel(stat)}>
                    {repoLabel(stat)}
                    {stat.linked && (
                      <Badge variant="outline" className="ml-2 font-normal">
                        {stat.primaryProject
                          ? `linked (counted in ${stat.primaryProject.name})`
                          : "linked"}
                      </Badge>
                    )}
                  </TableCell>
                  <TableCell className="text-right tabular-nums">{formatCount(stat.eventCount)}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatTokens(stat.tokensTotal)}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatCost(stat.costUsd)}</TableCell>
                  <TableCell className="text-right text-muted-foreground">
                    {stat.lastEventAt ? formatDistanceToNow(stat.lastEventAt) : "—"}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
            {totals && (
              <TableFooter>
                <TableRow>
                  <TableCell className="font-medium">Total (primary repositories only)</TableCell>
                  <TableCell className="text-right tabular-nums">{formatCount(totals.eventCount)}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatTokens(totals.tokensTotal)}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatCost(totals.costUsd)}</TableCell>
                  <TableCell />
                </TableRow>
              </TableFooter>
            )}
          </Table>
        ) : (
          <p className="text-sm text-muted-foreground">No repository usage in this period</p>
        )}
      </CardContent>
    </Card>
  );
}
