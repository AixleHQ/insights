import { afterEach, describe, expect, it, vi } from "vitest";
import {
  DEFAULT_DASHBOARD_TIMEZONE,
  addCivilDays,
  civilToday,
  civilWeekday,
  filterTimezones,
  formatBucketDate,
  getAllTimezones,
  getDashboardTimezone,
  getDatePreset,
  getUtcOffsetLabel,
  resolveDashboardTimezone,
  setDashboardTimezone,
} from "./display-timezone";
import { formatDateTime, formatEventDate } from "./formatters";

describe("formatBucketDate", () => {
  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
  });

  it("labels 2026-08-25 as Aug 25 in America/Los_Angeles (not Aug 24)", () => {
    expect(
      formatBucketDate("2026-08-25", { month: "short", day: "numeric" }, "America/Los_Angeles"),
    ).toBe("Aug 25");
    expect(
      formatBucketDate("2026-08-25", { weekday: "short" }, "America/Los_Angeles"),
    ).toBe("Tue");
  });

  it("labels 2026-08-25 as Tue in UTC", () => {
    expect(formatBucketDate("2026-08-25", { weekday: "short" }, "UTC")).toBe("Tue");
  });

  it("defaults the module zone to UTC", () => {
    expect(getDashboardTimezone()).toBe("UTC");
  });
});

describe("resolveDashboardTimezone", () => {
  it("defaults missing or blank values to UTC", () => {
    expect(resolveDashboardTimezone(undefined)).toBe("UTC");
    expect(resolveDashboardTimezone(null)).toBe("UTC");
    expect(resolveDashboardTimezone("")).toBe("UTC");
    expect(resolveDashboardTimezone("   ")).toBe("UTC");
  });

  it("keeps a valid IANA id", () => {
    expect(resolveDashboardTimezone("America/New_York")).toBe("America/New_York");
  });

  it("falls back to UTC for garbage", () => {
    expect(resolveDashboardTimezone("Not/AZone")).toBe("UTC");
  });
});

describe("getAllTimezones", () => {
  it("returns a non-empty array including UTC and Europe/Berlin", () => {
    const zones = getAllTimezones();
    expect(zones.length).toBeGreaterThan(100);
    expect(zones).toContain("UTC");
    expect(zones).toContain("Europe/Berlin");
  });
});

describe("getUtcOffsetLabel", () => {
  it("returns UTC+0 for UTC", () => {
    expect(getUtcOffsetLabel("UTC")).toBe("UTC+0");
  });

  it("returns a negative offset for America/New_York", () => {
    const label = getUtcOffsetLabel("America/New_York");
    expect(label).toMatch(/^UTC-/);
  });

  it("returns a positive or zero offset for Asia/Tokyo", () => {
    const label = getUtcOffsetLabel("Asia/Tokyo");
    expect(label).toMatch(/^UTC\+/);
  });
});

describe("filterTimezones", () => {
  it("returns all zones for an empty query", () => {
    const all = getAllTimezones();
    expect(filterTimezones("").length).toBe(all.length);
  });

  it("matches IANA name fragment", () => {
    expect(filterTimezones("Europe/Berlin")).toContain("Europe/Berlin");
  });

  it("matches city segment case-insensitively", () => {
    expect(filterTimezones("berl")).toContain("Europe/Berlin");
  });

  it("returns empty array for a nonsense query", () => {
    expect(filterTimezones("xyzland_no_match")).toHaveLength(0);
  });

  it("filters against a custom list", () => {
    const list = ["UTC", "Europe/Berlin", "America/New_York"] as const;
    expect(filterTimezones("berl", list)).toEqual(["Europe/Berlin"]);
  });
});

describe("civil calendar helpers", () => {
  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
    vi.useRealTimers();
  });

  it("addCivilDays walks YYYY-MM-DD without a Date parse of the key", () => {
    expect(addCivilDays("2026-08-25", 1)).toBe("2026-08-26");
    expect(addCivilDays("2026-08-31", 1)).toBe("2026-09-01");
    expect(addCivilDays("2026-08-25", -1)).toBe("2026-08-24");
  });

  it("civilWeekday is the Gregorian weekday of the bucket key", () => {
    expect(civilWeekday("2026-08-25")).toBe(2); // Tuesday
    expect(civilWeekday("2026-08-23")).toBe(0); // Sunday
  });

  it("civilToday is the org-zone civil date, not UTC toISOString", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-08-25T22:00:00Z"));
    setDashboardTimezone("Asia/Tokyo");
    expect(civilToday()).toBe("2026-08-26");
    setDashboardTimezone("UTC");
    expect(civilToday()).toBe("2026-08-25");
  });
});

describe("getDatePreset (Events-tab presets, AIX-498 / AIX-750)", () => {
  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
    vi.useRealTimers();
  });

  it("'today' at UTC+2 just past local midnight is still the org's (UTC) previous day", () => {
    // Browser at UTC+2 reads 2026-08-26 00:30; the UTC org is still on 2026-08-25.
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-08-25T22:30:00Z"));
    setDashboardTimezone("UTC");
    expect(getDatePreset("today")).toEqual({ from: "2026-08-25", to: "2026-08-25" });
    expect(getDatePreset("yesterday")).toEqual({ from: "2026-08-24", to: "2026-08-24" });
  });

  it("follows the org zone when it is ahead of UTC", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-08-25T22:30:00Z"));
    setDashboardTimezone("Europe/Berlin"); // UTC+2 → already Aug 26
    expect(getDatePreset("today")).toEqual({ from: "2026-08-26", to: "2026-08-26" });
  });

  it("this_week starts on Monday and this_month on the 1st, in the org zone", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-08-26T12:00:00Z")); // Wednesday
    setDashboardTimezone("UTC");
    expect(getDatePreset("this_week")).toEqual({ from: "2026-08-24", to: "2026-08-26" });
    expect(getDatePreset("this_month")).toEqual({ from: "2026-08-01", to: "2026-08-26" });
  });

  it("this_week on Sunday reaches back six days", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-08-30T12:00:00Z"));
    setDashboardTimezone("UTC");
    expect(getDatePreset("this_week")).toEqual({ from: "2026-08-24", to: "2026-08-30" });
  });
});

describe("formatDateTime shares the dashboard zone", () => {
  afterEach(() => setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE));

  it("renders the same instant in the dashboard zone regardless of browser zone", () => {
    const iso = "2026-08-25T23:30:00Z";
    setDashboardTimezone("UTC");
    expect(formatDateTime(iso)).toMatch(/Aug 25, 2026/);
    setDashboardTimezone("Asia/Tokyo");
    expect(formatDateTime(iso)).toMatch(/Aug 26, 2026/);
  });

  it("day-granularity event dates stay on their civil UTC date", () => {
    setDashboardTimezone("America/Los_Angeles");
    expect(formatEventDate("2026-08-25T00:00:00Z")).toBe("Aug 25, 2026");
  });
});
