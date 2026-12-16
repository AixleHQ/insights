import { Folder } from "lucide-react";
import { Link } from "react-router-dom";
import { Card, CardContent, CardHeader, CardTitle, CardDescription } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { useMemberStats } from "@/hooks/useApi";
import { AppRoutes } from "@/lib/routes";

interface Props {
  orgId: string;
  userId: string;
}

export function PersonalProjectsSection({ orgId, userId }: Props) {
  // Member stats lists projects this user belongs to, plus projects they have
  // events in. GET /organizations/:id/projects is org-scoped and shows every
  // project to owners — too broad for the Personal tab (AIX-823).
  const { data, isLoading, isError } = useMemberStats(orgId, userId, "all");
  const projects = data?.projects ?? [];

  const count = projects.length;

  return (
    <Card>
      <CardHeader className="pb-3">
        <CardTitle className="type-body-lg font-medium">Projects</CardTitle>
        <CardDescription className="type-caption text-muted-foreground">
          {isLoading ? <Skeleton className="h-4 w-20" /> : `${count} ${count === 1 ? "project" : "projects"}`}
        </CardDescription>
      </CardHeader>
      <CardContent>
        {isLoading ? (
          <div className="grid grid-cols-2 gap-3">
            {[1, 2, 3, 4].map((i) => (
              <Skeleton key={i} className="h-9 w-full rounded-md" />
            ))}
          </div>
        ) : isError ? (
          <p className="type-caption text-destructive">Could not load projects.</p>
        ) : count === 0 ? (
          <p className="type-caption text-muted-foreground">No projects yet.</p>
        ) : (
          <div className="grid grid-cols-2 gap-3">
            {projects.map((p) => (
              <Link
                key={p.id}
                to={AppRoutes.projects.detail(p.id)}
                className="flex items-center gap-2 rounded-md border border-border px-3 py-2 hover:bg-muted/50 transition-colors"
              >
                <Folder className="size-4 shrink-0 text-muted-foreground" />
                <span className="type-body-sm truncate">{p.name}</span>
              </Link>
            ))}
          </div>
        )}
      </CardContent>
    </Card>
  );
}
