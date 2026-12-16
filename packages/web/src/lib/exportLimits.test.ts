import { describe, it, expect } from "vitest";
import { exportLimitHint } from "./exportLimits";

describe("exportLimitHint", () => {
  it("shows the server-provided limit", () => {
    expect(exportLimitHint(25000)).toBe(
      "Exports are limited to 25,000 events. Apply filters or narrow the date range."
    );
    expect(exportLimitHint(50000)).toContain("50,000 events");
  });

  it("falls back to a generic hint while the limit is unknown", () => {
    expect(exportLimitHint(undefined)).toContain("a limited number of events");
    expect(exportLimitHint(null)).toContain("a limited number of events");
  });
});
