export type ViewerStatus = "viewer" | "not-viewer" | "loading";

interface ViewerInput {
  orgRole: string | null | undefined;
  projects: { currentUserRole?: "owner" | "member" | "viewer" | null }[] | undefined;
  /** True only while the projects query is actually fetching; a disabled or errored query is not loading. */
  projectsLoading?: boolean;
}

/**
 * FLOW-60 (US 6 / US 22): a viewer owns nothing, so the dashboard has no Personal tab for them.
 * - org role `viewer` → viewer immediately;
 * - org owner → never a viewer (no project load needed);
 * - otherwise a viewer only when they hold at least one project and every project role is `viewer`;
 * - `loading` only while the project query is in flight; a disabled or errored query (no data) is `not-viewer`.
 */
export function getViewerStatus({ orgRole, projects, projectsLoading = false }: ViewerInput): ViewerStatus {
  if (orgRole === "viewer") return "viewer";
  if (orgRole === "owner") return "not-viewer";
  if (projects === undefined) return projectsLoading ? "loading" : "not-viewer";
  if (projects.length > 0 && projects.every((p) => p.currentUserRole === "viewer")) return "viewer";
  return "not-viewer";
}
