import { GitCommitHorizontal, GitPullRequest, Info } from "lucide-react";
import { useFeaturesByProject } from "@/hooks/useApi";
import type { FeatureSlice } from "@/lib/types";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { Skeleton } from "@/components/ui/skeleton";
import { formatCount } from "@/lib/formatters";
import { ChangedLinesCell } from "@/components/dashboard/ChangedLinesCell";

function Participants({ feature }: { feature: FeatureSlice }) {
  if (feature.participants.length === 0) return <>—</>;
  const names = feature.participants.map((p) => p.name).join(", ");
  return (
    <span className="truncate" title={names}>
      {names}
    </span>
  );
}

interface ProjectFeaturesTabProps {
  projectId: string;
  orgId: string;
}

// Feature (ticket-ref) rollup for a project. Refs are parsed from commit messages and PR titles
// (e.g. "AIX-781"). Activity only — no spend is derived.
export function ProjectFeaturesTab({ projectId, orgId }: ProjectFeaturesTabProps) {
  const { data, isLoading } = useFeaturesByProject(orgId, projectId);
  const features = data?.data ?? [];

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">Features</CardTitle>
        <CardDescription className="flex items-center gap-1.5">
          <Info className="size-3.5 shrink-0" />
          Ticket references parsed from commit messages and PR titles.
        </CardDescription>
      </CardHeader>
      <CardContent className="p-0">
        {isLoading ? (
          <div className="space-y-0">
            {Array.from({ length: 5 }).map((_, i) => (
              <div key={i} className="flex items-center gap-4 border-t px-6 py-3">
                <Skeleton className="h-4 w-24" />
                <Skeleton className="h-4 flex-1" />
                <Skeleton className="h-4 w-16" />
              </div>
            ))}
          </div>
        ) : features.length === 0 ? (
          <p className="text-sm text-muted-foreground text-center py-8 px-6">
            No feature references found for this project in the selected period.
          </p>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Feature</TableHead>
                <TableHead className="text-right">Commits</TableHead>
                <TableHead className="text-right">PRs</TableHead>
                <TableHead className="text-right">Lines</TableHead>
                <TableHead>Participants</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {features.map((f) => (
                <TableRow key={f.ref}>
                  <TableCell className="font-mono text-sm">{f.ref}</TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    <span className="inline-flex items-center justify-end gap-1">
                      <GitCommitHorizontal className="size-3.5" />
                      {f.commits > 0 ? formatCount(f.commits) : "—"}
                    </span>
                  </TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    <span className="inline-flex items-center justify-end gap-1">
                      <GitPullRequest className="size-3.5" />
                      {f.prs > 0 ? formatCount(f.prs) : "—"}
                    </span>
                  </TableCell>
                  <TableCell className="text-right tabular-nums text-muted-foreground">
                    <ChangedLinesCell value={f.changed_lines} partial={f.lines_partial} />
                  </TableCell>
                  <TableCell className="max-w-[220px] text-sm text-muted-foreground">
                    <Participants feature={f} />
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </CardContent>
    </Card>
  );
}
