import type { ProjectRepository } from "@/hooks/useApi";

/** Sentinel sent as `repository_id` for events without a repository. */
export const NO_REPOSITORY = "none";

/**
 * The repository selection that is valid for the repositories currently in scope, or
 * undefined (all repositories). Covers project changed/cleared, <2 repos, repositories
 * still loading and a selected repository that was removed.
 */
export function resolveRepositoryId(
  repositories: ProjectRepository[] | undefined,
  repositoryId: string | undefined,
): string | undefined {
  if (!repositories || repositories.length < 2 || !repositoryId) return undefined;
  if (repositoryId === NO_REPOSITORY || repositories.some((r) => r.id === repositoryId)) {
    return repositoryId;
  }
  return undefined;
}
