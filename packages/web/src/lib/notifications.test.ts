import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  buildDemoNotifications,
  filterNotifications,
  readNotificationDemoMode,
  formatLifecycleLabel,
  formatUnreadBadge,
  groupNotificationsByDate,
  migrateNotification,
  migrateNotifications,
  notificationGroupLabel,
  notificationHref,
  uniqueScopeOptions,
  type Notification,
} from "./notifications";

const NOW = new Date("2026-07-27T15:00:00Z");

function notification(overrides: Partial<Notification> = {}): Notification {
  return {
    id: "n-1",
    title: "Title",
    description: "Body",
    kind: "cost_alert",
    scopeKind: "org",
    scopeLabel: "Org-wide",
    lifecycle: "active",
    resolvedAt: null,
    read: false,
    timestamp: NOW.getTime(),
    href: "/",
    ...overrides,
  };
}

describe("formatUnreadBadge", () => {
  it("returns null when there are no unread items", () => {
    expect(formatUnreadBadge(0)).toBeNull();
  });

  it("prefixes the count with + up to 9", () => {
    expect(formatUnreadBadge(1)).toBe("+1");
    expect(formatUnreadBadge(5)).toBe("+5");
    expect(formatUnreadBadge(9)).toBe("+9");
  });

  it("collapses 10 or more to +9", () => {
    expect(formatUnreadBadge(10)).toBe("+9");
    expect(formatUnreadBadge(99)).toBe("+9");
  });
});

describe("notificationHref", () => {
  it("routes each kind to its source surface", () => {
    expect(notificationHref("cost_alert")).toBe("/");
    expect(notificationHref("token_alert")).toBe("/");
    expect(notificationHref("risk_alert")).toBe("/events");
    expect(notificationHref("retention_warning")).toBe("/settings");
  });
});

describe("formatLifecycleLabel", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(NOW);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("labels an open threshold as Still active", () => {
    expect(formatLifecycleLabel("active", null)).toBe("Still active");
  });

  it("labels a closed threshold with relative time", () => {
    const twoHoursAgo = NOW.getTime() - 2 * 60 * 60 * 1000;
    expect(formatLifecycleLabel("resolved", twoHoursAgo)).toBe("Resolved 2h ago");
  });
});

describe("notificationGroupLabel", () => {
  it("uses Today, Yesterday, then the calendar date", () => {
    expect(notificationGroupLabel(NOW.getTime(), NOW)).toBe("Today");
    expect(notificationGroupLabel(NOW.getTime() - 24 * 60 * 60 * 1000, NOW)).toBe("Yesterday");
    expect(notificationGroupLabel(new Date("2026-07-25T12:00:00Z").getTime(), NOW)).toBe(
      "July 25",
    );
  });
});

describe("groupNotificationsByDate", () => {
  it("sorts reverse-chronological and buckets by local day", () => {
    const items = [
      notification({ id: "old", timestamp: new Date("2026-07-25T12:00:00Z").getTime() }),
      notification({ id: "now", timestamp: NOW.getTime() }),
      notification({
        id: "later-today",
        timestamp: NOW.getTime() - 5 * 60 * 1000,
      }),
    ];

    const groups = groupNotificationsByDate(items, NOW);
    expect(groups.map((g) => g.label)).toEqual(["Today", "July 25"]);
    expect(groups[0].notifications.map((n) => n.id)).toEqual(["now", "later-today"]);
  });
});

describe("filterNotifications", () => {
  const items = [
    notification({ id: "unread-cost", kind: "cost_alert", read: false, scopeKind: "org", scopeLabel: "Org-wide" }),
    notification({
      id: "read-risk",
      kind: "risk_alert",
      read: true,
      scopeKind: "project",
      scopeLabel: "/Atlas",
    }),
    notification({
      id: "unread-personal",
      kind: "token_alert",
      read: false,
      scopeKind: "personal",
      scopeLabel: "Your usage",
    }),
  ];

  it("keeps only unread items", () => {
    const filtered = filterNotifications(items, {
      unreadOnly: true,
      kind: "all",
      scopeKey: "all",
    });
    expect(filtered.map((n) => n.id)).toEqual(["unread-cost", "unread-personal"]);
  });

  it("filters by kind and project scope key", () => {
    expect(
      filterNotifications(items, { unreadOnly: false, kind: "risk_alert", scopeKey: "all" }).map(
        (n) => n.id,
      ),
    ).toEqual(["read-risk"]);

    expect(
      filterNotifications(items, {
        unreadOnly: false,
        kind: "all",
        scopeKey: "project:/Atlas",
      }).map((n) => n.id),
    ).toEqual(["read-risk"]);
  });
});

describe("uniqueScopeOptions", () => {
  it("dedupes scopes and preserves labels", () => {
    const options = uniqueScopeOptions([
      notification({ scopeKind: "org", scopeLabel: "Org-wide" }),
      notification({ id: "p", scopeKind: "project", scopeLabel: "/Atlas" }),
      notification({ id: "p2", scopeKind: "project", scopeLabel: "/Atlas" }),
    ]);
    expect(options).toEqual([
      { key: "org", label: "Org-wide" },
      { key: "project:/Atlas", label: "/Atlas" },
    ]);
  });
});

describe("migrateNotification", () => {
  it("maps the legacy type field onto the four kinds", () => {
    const migrated = migrateNotification({
      id: "legacy",
      title: "Alert",
      description: "Body",
      read: false,
      timestamp: 1,
      type: "alert",
    });
    expect(migrated).toMatchObject({
      kind: "risk_alert",
      scopeKind: "org",
      scopeLabel: "Org-wide",
      lifecycle: "active",
      href: "/events",
    });
  });

  it("drops malformed rows", () => {
    expect(migrateNotifications([{ title: "no id" }, null, "x"])).toEqual([]);
  });
});

describe("buildDemoNotifications", () => {
  it("covers all four kinds, scopes, and both lifecycles", () => {
    const demo = buildDemoNotifications(NOW);
    expect(demo.length).toBeGreaterThanOrEqual(8);
    expect(new Set(demo.map((n) => n.kind)).size).toBe(4);
    expect(new Set(demo.map((n) => n.scopeKind)).size).toBe(3);
    expect(demo.some((n) => n.lifecycle === "active")).toBe(true);
    expect(demo.some((n) => n.lifecycle === "resolved")).toBe(true);
    expect(demo.some((n) => n.read)).toBe(true);
    expect(demo.some((n) => !n.read)).toBe(true);
  });
});

describe("readNotificationDemoMode", () => {
  it("reads the query param in Vite dev", () => {
    expect(
      readNotificationDemoMode("?demoNotifications=1", { isDev: true, appEnv: "production" }),
    ).toBe("1");
  });

  it("reads the query param on staging builds", () => {
    expect(
      readNotificationDemoMode("?demoNotifications=error", {
        isDev: false,
        appEnv: "staging",
      }),
    ).toBe("error");
  });

  it("ignores the query param in production", () => {
    expect(
      readNotificationDemoMode("?demoNotifications=1", { isDev: false, appEnv: "production" }),
    ).toBeNull();
  });
});
