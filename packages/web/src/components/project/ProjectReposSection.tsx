import { useState } from "react";
import { GitBranch, Github, ExternalLink, Plus, Unlink, HardDrive } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { formatDistanceToNow } from "@/lib/utils";
import type { ProjectRepository } from "@/hooks/useApi";

interface ProjectReposSectionProps {
  repositories: ProjectRepository[] | undefined;
  isLoading?: boolean;
  className?: string;
  onConnectRepo?: () => void;
  onDisconnect?: (repoId: string) => Promise<unknown>;
}

function getProviderIcon(provider: string) {
  switch (provider.toLowerCase()) {
    case "github":
      return Github;
    default:
      return GitBranch;
  }
}

export function ProjectReposSection({ repositories, isLoading, className, onConnectRepo, onDisconnect }: ProjectReposSectionProps) {
  const [disconnectTarget, setDisconnectTarget] = useState<{ id: string; name: string; isPrimary: boolean } | null>(null);

  if (isLoading) {
    return (
      <Card className={className}>
        <CardHeader className="pb-3">
          <div className="flex items-center gap-2">
            <GitBranch className="size-4 text-muted-foreground" />
            <CardTitle className="text-base">Repositories</CardTitle>
          </div>
          <CardDescription>Loading repositories...</CardDescription>
        </CardHeader>
        <CardContent>
          <div className="space-y-2">
            {Array.from({ length: 2 }).map((_, i) => (
              <Skeleton key={i} className="h-14" />
            ))}
          </div>
        </CardContent>
      </Card>
    );
  }

  const repoCount = repositories?.length || 0;

  return (
    <>
    <Card className={className}>
      <CardHeader className="pb-3">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2">
            <GitBranch className="size-4 text-muted-foreground" />
            <CardTitle className="text-base">Repositories</CardTitle>
          </div>
          {onConnectRepo && (
            <Button size="sm" variant="outline" onClick={onConnectRepo} className="gap-1">
              <Plus className="size-3" /> Connect Repository
            </Button>
          )}
        </div>
        <CardDescription>
          {repoCount} {repoCount === 1 ? "repository" : "repositories"} linked
        </CardDescription>
      </CardHeader>
      <CardContent>
        {repoCount > 0 ? (
          <div className="space-y-2">
            {repositories?.map((repo) => {
              const isLocal = repo.provider.toLowerCase() === "local";
              const ProviderIcon = isLocal ? HardDrive : getProviderIcon(repo.provider);
              const label = repo.fullName || repo.name || repo.gitRemoteUrl || "Unknown repository";
              const secondaryText = isLocal
                ? repo.gitRemoteUrl
                : repo.lastSyncAt
                  ? `Synced ${formatDistanceToNow(repo.lastSyncAt)}`
                  : null;

              const inner = (
                <>
                  <div className="flex size-8 items-center justify-center rounded bg-muted shrink-0">
                    <ProviderIcon className="size-4 text-muted-foreground" />
                  </div>
                  <div className="min-w-0">
                    <p className="truncate text-sm font-medium group-hover:underline">
                      {label}
                    </p>
                    {secondaryText && (
                      <p className="truncate text-xs text-muted-foreground">{secondaryText}</p>
                    )}
                  </div>
                </>
              );

              return (
                <div
                  key={repo.id}
                  className="group flex items-center justify-between rounded-lg border p-3 transition-colors hover:bg-muted/50"
                >
                  {repo.url ? (
                    <a
                      href={repo.url}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="flex items-center gap-3 min-w-0 flex-1"
                    >
                      {inner}
                    </a>
                  ) : (
                    <div className="flex items-center gap-3 min-w-0 flex-1">{inner}</div>
                  )}
                  <div className="flex items-center gap-2 shrink-0 ml-2">
                    {!repo.isPrimary && (
                      <Badge variant="outline" className="text-xs">
                        Linked
                      </Badge>
                    )}
                    {isLocal ? (
                      <Badge variant="secondary" className="text-xs gap-1">
                        <HardDrive className="size-3" /> Local
                      </Badge>
                    ) : (
                      <Badge variant={repo.isActive ? "default" : "secondary"} className="text-xs">
                        {repo.isActive ? "Active" : "Inactive"}
                      </Badge>
                    )}
                    {repo.url && (
                      <a
                        href={repo.url}
                        target="_blank"
                        rel="noopener noreferrer"
                        aria-label={`Open ${label} in ${repo.provider}`}
                        className="text-muted-foreground opacity-0 transition-opacity hover:text-foreground focus-visible:opacity-100 group-hover:opacity-100"
                      >
                        <ExternalLink className="size-4" />
                      </a>
                    )}
                    {onDisconnect && (
                      <Button
                        size="icon"
                        variant="ghost"
                        className="size-7 opacity-0 transition-opacity group-hover:opacity-100 text-muted-foreground hover:text-destructive"
                        aria-label={`${repo.isPrimary ? "Disconnect" : "Remove"} ${label}${repo.isPrimary ? "" : " from project"}`}
                        onClick={() => setDisconnectTarget({ id: repo.id, name: label, isPrimary: repo.isPrimary })}
                      >
                        <Unlink className="size-3.5" />
                      </Button>
                    )}
                  </div>
                </div>
              );
            })}
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">No repositories linked to this project</p>
        )}
      </CardContent>
    </Card>

    <AlertDialog open={disconnectTarget !== null} onOpenChange={(open) => !open && setDisconnectTarget(null)}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>
            {disconnectTarget?.isPrimary ? "Disconnect repository?" : "Remove from project?"}
          </AlertDialogTitle>
          <AlertDialogDescription>
            {disconnectTarget?.isPrimary ? (
              <>
                <strong>{disconnectTarget?.name}</strong> will be unlinked from this project. Existing commit history will be preserved.
              </>
            ) : (
              <>
                <strong>{disconnectTarget?.name}</strong> will be removed from this project. It stays linked to its primary project and its usage history is untouched.
              </>
            )}
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
            onClick={() => {
              if (disconnectTarget) onDisconnect!(disconnectTarget.id);
              setDisconnectTarget(null);
            }}
          >
            {disconnectTarget?.isPrimary ? "Disconnect" : "Remove"}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
    </>
  );
}
