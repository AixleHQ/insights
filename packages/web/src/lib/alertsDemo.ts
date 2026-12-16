import type { Alert } from "@/lib/types";

/** Query-param QA seed. Allowed in Vite dev and on staging builds, never production. */
export function readAlertDemoMode(
  search: string,
  env: { isDev: boolean; appEnv: string },
): string | null {
  if (!env.isDev && env.appEnv !== "staging") return null;
  return new URLSearchParams(search).get("demoAlerts");
}

export function buildDemoAlerts(now = Date.now()): Alert[] {
  return [
    { id: "1", organization_id: "org", severity: "critical", title: "Cost threshold exceeded",    message: "Monthly cost reached $1,250 — 25% over the $1,000 threshold. Triggered by a spike in GPT-4o usage across 3 projects.", is_read: false, created_at: new Date(now - 1000 * 60 * 14).toISOString(),           triggered_by: "Alice Johnson",  project_name: "Backend API",   project_id: "p1", notification_status: "sent" },
    { id: "2", organization_id: "org", severity: "error",    title: "High risk content detected",  message: "A prompt containing potentially sensitive PII was flagged. Content matched rule: SSN pattern.",                          is_read: false, created_at: new Date(now - 1000 * 60 * 60 * 2).toISOString(),  triggered_by: "Bob Smith",      project_name: "Data Pipeline", project_id: "p2", event_id: "evt-001", notification_status: "sent" },
    { id: "3", organization_id: "org", severity: "warning",  title: "Token threshold exceeded",    message: "Token usage reached 1.2M this week, exceeding the 1M limit. Usage concentrated in the code completion assistant.",      is_read: true,  created_at: new Date(now - 1000 * 60 * 60 * 24).toISOString(), triggered_by: "Carol Davis",    project_name: "Frontend App",  project_id: "p3", notification_status: "sent" },
    { id: "4", organization_id: "org", severity: "warning",  title: "Usage spike detected",         message: "Unusual increase of 340% in API calls detected between 14:00–15:00 UTC. May indicate a runaway script.",               is_read: true,  created_at: new Date(now - 1000 * 60 * 60 * 48).toISOString(), project_name: "Infra Tools",   project_id: "p1", notification_status: "failed" },
    { id: "5", organization_id: "org", severity: "error",    title: "High risk content detected",   message: "A prompt requesting database credential exfiltration was blocked. Source user flagged for review.",                     is_read: true,  created_at: new Date(now - 1000 * 60 * 60 * 72).toISOString(), triggered_by: "Dave Wilson",    project_name: "Backend API",   project_id: "p1", event_id: "evt-002", notification_status: "pending" },
  ];
}
