/**
 * Prompt text is visible to org owners, global admins and owners or viewers (PO/V)
 * of the event's project (PRD US 10 [AMENDED 2026-11-09]). The API is authoritative;
 * `ownsOrViewsProject` only drives UI hints.
 */
export function canViewEventPrompt(
  role: string | null | undefined,
  isGlobalAdmin = false,
  ownsOrViewsProject = false
): boolean {
  return role === "owner" || isGlobalAdmin || ownsOrViewsProject;
}

/**
 * Org owners, project owners and project viewers see the User column in EventsTable.
 * On the org Events page the flag means "owns at least one project in the current org".
 */
export function showEventsUserColumn(
  role: string | null | undefined,
  ownsOrViewsProject = false
): boolean {
  return role === "owner" || ownsOrViewsProject;
}

export type SortField = "created_at" | "tool_name" | "risk_level" | "cost_usd";
export type SortDirection = "asc" | "desc";

export const riskLevelOrder = {
  critical: 4,
  high: 3,
  medium: 2,
  low: 1,
  none: 0,
} as const;
