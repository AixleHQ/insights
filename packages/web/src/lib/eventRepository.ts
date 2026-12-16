import { isSafeUrl } from "@/lib/utils";

export interface EventRepositoryRef {
  name?: string | null;
  fullName?: string | null;
  url?: string | null;
}

export interface EventRepositoryDisplayInput {
  repository?: EventRepositoryRef | null;
  metadata?: Record<string, unknown> | null;
}

export interface EventRepositoryDisplay {
  label: string;
  href?: string;
}

function linkedRepository(repo: EventRepositoryRef): EventRepositoryDisplay | null {
  const label = (repo.fullName || repo.name || "").trim();
  if (!label) return null;
  const href = isSafeUrl(repo.url) ? repo.url : undefined;
  return href ? { label, href } : { label };
}

function repoNameFromMetadata(metadata: Record<string, unknown> | null | undefined): EventRepositoryDisplay | null {
  const raw = metadata?.repo_name;
  if (typeof raw !== "string") return null;
  const label = raw.trim();
  return label ? { label } : null;
}


/**
 * Linked repository → metadata.repo_name. Never a project field: one project has
 * many repositories, and the event's own remote is what selects one (AIX-859).
 */
export function eventRepositoryDisplay(
  source: EventRepositoryDisplayInput,
): EventRepositoryDisplay | null {
  if (source.repository) {
    const linked = linkedRepository(source.repository);
    if (linked) return linked;
  }
  return repoNameFromMetadata(source.metadata);
}
