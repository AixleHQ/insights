import { useState } from "react";
import { Network } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle, CardDescription } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Skeleton } from "@/components/ui/skeleton";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { useUserOrganizationsPage } from "@/hooks/useApi";

const ROLE_LABEL: Record<string, string> = {
  owner: "Owner",
  admin: "Admin",
  member: "Member",
};

export function PersonalOrganizationsSection() {
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState(25);
  const { data, isLoading, isError } = useUserOrganizationsPage({ page, perPage: pageSize });

  const orgs = data?.data;
  const rows = orgs?.length ?? 0;
  const totalCount = data?.meta?.total_count ?? rows;
  const totalPages = data?.meta?.total_pages ?? 1;

  // The page can fall past the last one after leaving an organization; clamp to the last valid page.
  if (data && totalPages >= 1 && page > totalPages) setPage(totalPages);

  const count = totalCount;

  return (
    <Card>
      <CardHeader className="pb-3">
        <CardTitle className="type-body-lg font-medium">Organizations</CardTitle>
        <CardDescription className="type-caption text-muted-foreground">
          {isLoading ? <Skeleton className="h-4 w-24" /> : `${count} ${count === 1 ? "organization" : "organizations"}`}
        </CardDescription>
      </CardHeader>
      <CardContent>
        {isLoading ? (
          <div className="space-y-2">
            {[1, 2].map((i) => (
              <Skeleton key={i} className="h-10 w-full rounded-md" />
            ))}
          </div>
        ) : isError ? (
          <p className="type-caption text-destructive">Could not load organizations.</p>
        ) : count === 0 ? (
          <p className="type-caption text-muted-foreground">No organizations yet.</p>
        ) : (
          <div className="space-y-2">
            {orgs!.map((org) => (
              <div
                key={org.id}
                className="flex items-center justify-between rounded-md border border-border px-3 py-2"
              >
                <div className="flex items-center gap-2">
                  <Network className="size-4 shrink-0 text-muted-foreground" />
                  <span className="type-body-sm">{org.name}</span>
                </div>
                {(org.userRole || org.user_role) && (
                  <Badge variant="outline" className="rounded-lg text-xs capitalize">
                    {ROLE_LABEL[(org.userRole || org.user_role)!] ?? (org.userRole || org.user_role)}
                  </Badge>
                )}
              </div>
            ))}
            <div className="flex flex-col gap-3 pt-2 text-sm text-muted-foreground sm:flex-row sm:items-center sm:justify-between">
              <div className="flex items-center gap-2">
                <p>{`Showing ${rows} of ${totalCount} ${totalCount === 1 ? "organization" : "organizations"}`}</p>
                <Select
                  value={String(pageSize)}
                  onValueChange={(v) => {
                    setPageSize(Number(v));
                    setPage(1);
                  }}
                >
                  <SelectTrigger className="h-8 w-auto" aria-label="Organizations per page">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    {[10, 25, 50, 100].map((n) => (
                      <SelectItem key={n} value={String(n)}>{n} / page</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              {totalPages > 1 && (
                <div className="flex items-center justify-between gap-2 sm:justify-end">
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => setPage((p) => Math.max(1, p - 1))}
                    disabled={page === 1}
                  >
                    Previous
                  </Button>
                  <span className="text-xs sm:text-sm">
                    Page {page} of {totalPages}
                  </span>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => setPage((p) => Math.min(totalPages, p + 1))}
                    disabled={page === totalPages}
                  >
                    Next
                  </Button>
                </div>
              )}
            </div>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
