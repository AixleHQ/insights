import { describe, expect, it } from "vitest";
import { projectConnectorsPollInterval } from "./useApi";
import type { ProjectConnector } from "@/lib/types";

const NOW = Date.parse("2026-11-03T12:00:00Z");

function connector(overrides: Partial<ProjectConnector>): ProjectConnector {
  return {
    id: "c1",
    connectorType: "anthropic",
    isActive: true,
    status: "connected",
    scope: "project",
    ...overrides,
  } as ProjectConnector;
}

describe("projectConnectorsPollInterval", () => {
  it("does not poll without connectors", () => {
    expect(projectConnectorsPollInterval(undefined, NOW)).toBe(false);
    expect(projectConnectorsPollInterval([], NOW)).toBe(false);
  });

  it("does not poll when no connector is syncing", () => {
    expect(projectConnectorsPollInterval([connector({ status: "connected" })], NOW)).toBe(false);
  });

  it("polls while a sync started recently", () => {
    const started = new Date(NOW - 30_000).toISOString();
    expect(projectConnectorsPollInterval([connector({ status: "testing", updatedAt: started })], NOW)).toBe(3_000);
  });

  it("stops polling once a sync has been stuck for over ten minutes", () => {
    const started = new Date(NOW - 11 * 60_000).toISOString();
    expect(projectConnectorsPollInterval([connector({ status: "testing", updatedAt: started })], NOW)).toBe(false);
  });

  it("keeps polling when the sync start time is unknown", () => {
    expect(projectConnectorsPollInterval([connector({ status: "testing" })], NOW)).toBe(3_000);
  });
});
