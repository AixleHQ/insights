import { describe, it, expect } from "vitest";
import { buildDemoAlerts, readAlertDemoMode } from "./alertsDemo";

describe("readAlertDemoMode", () => {
  it("reads the query param in Vite dev", () => {
    expect(
      readAlertDemoMode("?demoAlerts=1", { isDev: true, appEnv: "production" }),
    ).toBe("1");
  });

  it("reads the query param on staging builds", () => {
    expect(
      readAlertDemoMode("?demoAlerts=1", { isDev: false, appEnv: "staging" }),
    ).toBe("1");
  });

  it("ignores the query param in production", () => {
    expect(
      readAlertDemoMode("?demoAlerts=1", { isDev: false, appEnv: "production" }),
    ).toBeNull();
  });
});

describe("buildDemoAlerts", () => {
  it("returns the design-review fixture rows", () => {
    const demo = buildDemoAlerts();
    expect(demo).toHaveLength(5);
    expect(demo[0]?.title).toBe("Cost threshold exceeded");
    expect(new Set(demo.map((a) => a.notification_status))).toEqual(
      new Set(["sent", "failed", "pending"]),
    );
  });
});
