import { formatCost, formatPercent, formatTokens, formatLongUsDate } from "@/lib/formatters";
import { AppRoutes } from "@/lib/routes";
import { formatDistanceToNow, formatLocalDate } from "@/lib/utils";

export const NOTIFICATION_KINDS = [
  "cost_alert",
  "token_alert",
  "risk_alert",
  "retention_warning",
] as const;

export type NotificationKind = (typeof NOTIFICATION_KINDS)[number];

export type NotificationScopeKind = "org" | "project" | "personal";

export type AlertLifecycle = "active" | "resolved";

export interface Notification {
  id: string;
  title: string;
  description: string;
  kind: NotificationKind;
  scopeKind: NotificationScopeKind;
  scopeLabel: string;
  lifecycle: AlertLifecycle;
  resolvedAt: number | null;
  read: boolean;
  timestamp: number;
  href: string;
}

export const NOTIFICATION_KIND_LABELS: Record<NotificationKind, string> = {
  cost_alert: "Cost",
  token_alert: "Tokens",
  risk_alert: "Risk",
  retention_warning: "Retention",
};

export const POPOVER_LIMIT = 5;

export function notificationHref(kind: NotificationKind): string {
  switch (kind) {
    case "risk_alert":
      return AppRoutes.events.root;
    case "retention_warning":
      return AppRoutes.settings.root;
    default:
      return AppRoutes.dashboard;
  }
}

export function formatUnreadBadge(count: number): string | null {
  if (count <= 0) return null;
  if (count > 9) return "+9";
  return `+${count}`;
}

export function formatLifecycleLabel(
  lifecycle: AlertLifecycle,
  resolvedAt: number | null,
): string {
  if (lifecycle === "active") return "Still active";
  return `Resolved ${formatDistanceToNow(resolvedAt ? new Date(resolvedAt) : null)}`;
}

export function notificationGroupLabel(timestamp: number, now = new Date()): string {
  const date = new Date(timestamp);
  const today = formatLocalDate(now);
  const thatDay = formatLocalDate(date);
  if (thatDay === today) return "Today";

  const yesterday = new Date(now);
  yesterday.setDate(yesterday.getDate() - 1);
  if (thatDay === formatLocalDate(yesterday)) return "Yesterday";

  return date.toLocaleDateString("en-US", { month: "long", day: "numeric" });
}

export interface NotificationGroup {
  label: string;
  notifications: Notification[];
}

export function groupNotificationsByDate(
  notifications: Notification[],
  now = new Date(),
): NotificationGroup[] {
  const sorted = [...notifications].sort((a, b) => b.timestamp - a.timestamp);
  const groups: NotificationGroup[] = [];
  for (const notification of sorted) {
    const label = notificationGroupLabel(notification.timestamp, now);
    const last = groups[groups.length - 1];
    if (last && last.label === label) {
      last.notifications.push(notification);
    } else {
      groups.push({ label, notifications: [notification] });
    }
  }
  return groups;
}

export interface NotificationFilters {
  unreadOnly: boolean;
  kind: NotificationKind | "all";
  scopeKey: string;
}

export function scopeKeyOf(notification: Notification): string {
  if (notification.scopeKind === "project") return `project:${notification.scopeLabel}`;
  return notification.scopeKind;
}

export function filterNotifications(
  notifications: Notification[],
  filters: NotificationFilters,
): Notification[] {
  return notifications.filter((notification) => {
    if (filters.unreadOnly && notification.read) return false;
    if (filters.kind !== "all" && notification.kind !== filters.kind) return false;
    if (filters.scopeKey !== "all" && scopeKeyOf(notification) !== filters.scopeKey) {
      return false;
    }
    return true;
  });
}

export function uniqueScopeOptions(
  notifications: Notification[],
): { key: string; label: string }[] {
  const seen = new Map<string, string>();
  for (const notification of notifications) {
    const key = scopeKeyOf(notification);
    if (!seen.has(key)) seen.set(key, notification.scopeLabel);
  }
  return [...seen.entries()].map(([key, label]) => ({ key, label }));
}

type LegacyStoredNotification = {
  id?: unknown;
  title?: unknown;
  description?: unknown;
  read?: unknown;
  timestamp?: unknown;
  type?: unknown;
  kind?: unknown;
  scopeKind?: unknown;
  scopeLabel?: unknown;
  lifecycle?: unknown;
  resolvedAt?: unknown;
  href?: unknown;
};

const LEGACY_KIND: Record<string, NotificationKind> = {
  alert: "risk_alert",
  info: "retention_warning",
  success: "token_alert",
  event: "cost_alert",
};

function isNotificationKind(value: unknown): value is NotificationKind {
  return typeof value === "string" && (NOTIFICATION_KINDS as readonly string[]).includes(value);
}

function isScopeKind(value: unknown): value is NotificationScopeKind {
  return value === "org" || value === "project" || value === "personal";
}

function defaultScopeLabel(scopeKind: NotificationScopeKind): string {
  if (scopeKind === "personal") return "Your usage";
  if (scopeKind === "org") return "Org-wide";
  return "Project";
}

export function migrateNotification(raw: unknown): Notification | null {
  if (!raw || typeof raw !== "object") return null;
  const stored = raw as LegacyStoredNotification;
  if (typeof stored.id !== "string" || typeof stored.title !== "string") return null;

  const kind: NotificationKind = isNotificationKind(stored.kind)
    ? stored.kind
    : LEGACY_KIND[typeof stored.type === "string" ? stored.type : ""] ?? "cost_alert";

  const scopeKind: NotificationScopeKind = isScopeKind(stored.scopeKind)
    ? stored.scopeKind
    : "org";

  return {
    id: stored.id,
    title: stored.title,
    description: typeof stored.description === "string" ? stored.description : "",
    kind,
    scopeKind,
    scopeLabel:
      typeof stored.scopeLabel === "string"
        ? stored.scopeLabel
        : defaultScopeLabel(scopeKind),
    lifecycle: stored.lifecycle === "resolved" ? "resolved" : "active",
    resolvedAt: typeof stored.resolvedAt === "number" ? stored.resolvedAt : null,
    read: Boolean(stored.read),
    timestamp: typeof stored.timestamp === "number" ? stored.timestamp : Date.now(),
    href: typeof stored.href === "string" ? stored.href : notificationHref(kind),
  };
}

export function migrateNotifications(raw: unknown): Notification[] {
  if (!Array.isArray(raw)) return [];
  return raw
    .map(migrateNotification)
    .filter((notification): notification is Notification => notification !== null);
}

export function buildDemoNotifications(now = new Date()): Notification[] {
  const t = now.getTime();
  const minutes = (count: number) => t - count * 60 * 1000;
  const hours = (count: number) => t - count * 60 * 60 * 1000;
  const days = (count: number) => t - count * 24 * 60 * 60 * 1000;
  const purgeOn = new Date(now);
  purgeOn.setDate(purgeOn.getDate() + 3);

  return [
    {
      id: "demo-risk-atlas",
      title: "3 critical risk findings in Atlas",
      description: "Secrets detected in 2 files, PII in 1",
      kind: "risk_alert",
      scopeKind: "project",
      scopeLabel: "/Atlas",
      lifecycle: "active",
      resolvedAt: null,
      read: false,
      timestamp: minutes(2),
      href: notificationHref("risk_alert"),
    },
    {
      id: "demo-cost-org",
      title: "Daily cost threshold exceeded",
      description: `${formatCost(127.4)} spent today — ${formatPercent(127, 0)} of the ${formatCost(100)} daily limit`,
      kind: "cost_alert",
      scopeKind: "org",
      scopeLabel: "Org-wide",
      lifecycle: "active",
      resolvedAt: null,
      read: false,
      timestamp: minutes(18),
      href: notificationHref("cost_alert"),
    },
    {
      id: "demo-cost-atlas",
      title: "Project spend is 2.1× the Atlas budget",
      description: `${formatCost(84.2)} this week against a ${formatCost(40)} project cap. Claude Code is ${formatPercent(68, 0)} of the overage.`,
      kind: "cost_alert",
      scopeKind: "project",
      scopeLabel: "/Atlas",
      lifecycle: "active",
      resolvedAt: null,
      read: false,
      timestamp: minutes(45),
      href: notificationHref("cost_alert"),
    },
    {
      id: "demo-token-personal",
      title: "Monthly token budget exceeded",
      description: `${formatTokens(12_400_000)} tokens used — ${formatPercent(124, 0)} of the ${formatTokens(10_000_000)} monthly limit`,
      kind: "token_alert",
      scopeKind: "personal",
      scopeLabel: "Your usage",
      lifecycle: "resolved",
      resolvedAt: hours(2),
      read: false,
      timestamp: hours(3),
      href: notificationHref("token_alert"),
    },
    {
      id: "demo-risk-org",
      title: "High-severity secret scan across 4 repos",
      description: "AWS keys in 2 events, GitHub PATs in 1, and a database URL in 1. Open Events to review the flagged prompts.",
      kind: "risk_alert",
      scopeKind: "org",
      scopeLabel: "Org-wide",
      lifecycle: "active",
      resolvedAt: null,
      read: false,
      timestamp: hours(5),
      href: notificationHref("risk_alert"),
    },
    {
      id: "demo-retention",
      title: "Retention purge in 3 days",
      description: `${formatTokens(1_200_000)} events older than 90 days will be deleted on ${formatLongUsDate(purgeOn)}`,
      kind: "retention_warning",
      scopeKind: "org",
      scopeLabel: "Org-wide",
      lifecycle: "active",
      resolvedAt: null,
      read: true,
      timestamp: days(1),
      href: notificationHref("retention_warning"),
    },
    {
      id: "demo-token-beacon",
      title: "Beacon token spike overnight",
      description: `${formatTokens(2_800_000)} tokens between 01:00–04:00 — mostly sonnet-4. Open the project dashboard to inspect the models.`,
      kind: "token_alert",
      scopeKind: "project",
      scopeLabel: "/Beacon",
      lifecycle: "resolved",
      resolvedAt: hours(20),
      read: true,
      timestamp: hours(26),
      href: notificationHref("token_alert"),
    },
    {
      id: "demo-risk-beacon",
      title: "1 critical risk finding in Beacon",
      description: "Secrets detected in 1 file",
      kind: "risk_alert",
      scopeKind: "project",
      scopeLabel: "/Beacon",
      lifecycle: "resolved",
      resolvedAt: days(4),
      read: true,
      timestamp: days(6),
      href: notificationHref("risk_alert"),
    },
    {
      id: "demo-cost-resolved",
      title: "Daily cost alert cleared",
      description: `Spend dropped to ${formatCost(62.1)} after the Cursor connector paused. Threshold is ${formatCost(100)}.`,
      kind: "cost_alert",
      scopeKind: "org",
      scopeLabel: "Org-wide",
      lifecycle: "resolved",
      resolvedAt: days(7),
      read: true,
      timestamp: days(8),
      href: notificationHref("cost_alert"),
    },
  ];
}

/** Query-param QA seed. Allowed in Vite dev and on staging builds, never production. */
export function readNotificationDemoMode(
  search: string,
  env: { isDev: boolean; appEnv: string },
): string | null {
  if (!env.isDev && env.appEnv !== "staging") return null;
  return new URLSearchParams(search).get("demoNotifications");
}
