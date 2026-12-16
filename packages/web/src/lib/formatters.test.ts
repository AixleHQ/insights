import { afterEach, describe, expect, it, vi } from "vitest";
import {
  formatMonthLabel,
  formatCost,
  formatCostOrUnknown,
  formatTokenCount,
  formatCostBasisBreakdown,
  getCostBasisLabel,
  COST_BASIS_LABELS,
  formatTokens,
  formatDateTime,
  formatEventDate,
  formatLongUsDate,
  formatMediumUsDate,
  formatScore,
  formatScoreValue,
  formatTimeAgoLong,
  formatPromptScore,
  formatSignedPercent,
  getEventActorLabel,
  isDayGranularityEvent,
  EventAttribution,
  formatSyncDuration,
  formatCountdown,
} from "./formatters";
import { DEFAULT_DASHBOARD_TIMEZONE, setDashboardTimezone } from "./display-timezone";

describe("formatCost", () => {
  it("returns $0.00 for zero", () => {
    expect(formatCost(0)).toBe("$0.00");
  });

  it("returns 6 decimal places for micro-costs < $0.001", () => {
    expect(formatCost(0.000123)).toBe("$0.000123");
  });

  it("returns 4 decimal places for costs < $0.01", () => {
    expect(formatCost(0.0012)).toBe("$0.0012");
  });

  it("returns US locale currency for normal amounts", () => {
    expect(formatCost(1234.56)).toBe("$1,234.56");
  });

  it("coerces string amounts from JSON", () => {
    expect(formatCost("12.34")).toBe("$12.34");
  });

  it("formats negative amounts with a leading minus, not micro-cost decimals", () => {
    expect(formatCost(-2793.73)).toBe("-$2,793.73");
  });

  it("formats small negative amounts without 6-decimal blowup", () => {
    expect(formatCost(-0.5)).toBe("-$0.50");
  });

  it("returns em dash for null", () => {
    expect(formatCost(null)).toBe("—");
  });

  it("returns em dash for undefined", () => {
    expect(formatCost(undefined)).toBe("—");
  });

  it("still returns $0.00 for a real zero", () => {
    expect(formatCost(0)).toBe("$0.00");
  });

  it('still returns $0.00 for string "0" (JSON coercion)', () => {
    expect(formatCost("0")).toBe("$0.00");
  });
});

describe("formatTokens", () => {
  it("returns exact number for < 1000", () => {
    expect(formatTokens(842)).toBe("842");
  });

  it("returns K suffix for thousands", () => {
    expect(formatTokens(125000)).toBe("125.0K");
  });

  it("returns M suffix for millions", () => {
    expect(formatTokens(1200000)).toBe("1.2M");
  });
});

describe("formatDateTime", () => {
  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
  });

  it("returns em dash for null, undefined, empty, and invalid", () => {
    expect(formatDateTime(null)).toBe("—");
    expect(formatDateTime(undefined)).toBe("—");
    expect(formatDateTime("")).toBe("—");
    expect(formatDateTime("   ")).toBe("—");
    expect(formatDateTime("not-a-date")).toBe("—");
  });

  it("returns a non-empty en-US datetime for valid ISO", () => {
    const s = formatDateTime("2024-06-15T14:30:00.000Z");
    expect(s).not.toBe("—");
    expect(s.length).toBeGreaterThan(4);
    expect(s).toMatch(/2024/);
  });

  it("renders in the dashboard timezone (same zone as the bucket labels)", () => {
    setDashboardTimezone("Pacific/Kiritimati"); // UTC+14
    expect(formatDateTime("2024-06-15T14:30:00.000Z")).toBe("Jun 16, 2024, 4:30 AM");
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
    expect(formatDateTime("2024-06-15T14:30:00.000Z")).toBe("Jun 15, 2024, 2:30 PM");
  });
});

describe("isDayGranularityEvent", () => {
  it("returns true for github_copilot regardless of timestamp", () => {
    expect(isDayGranularityEvent("github_copilot", "2026-06-22T14:30:00Z")).toBe(true);
  });

  it("returns false for precise-time connectors with non-midnight timestamps", () => {
    expect(isDayGranularityEvent("cursor", "2026-06-22T14:30:00Z")).toBe(false);
  });

  it("returns false for connectors not in the allowlist regardless of timestamp", () => {
    expect(isDayGranularityEvent("openrouter_api", "2026-06-22T00:00:00.000Z")).toBe(false);
    expect(isDayGranularityEvent("openrouter_api", "2026-06-22T14:00:00Z")).toBe(false);
  });

  it("returns false when toolName is missing", () => {
    expect(isDayGranularityEvent(undefined)).toBe(false);
  });
});

describe("formatEventDate", () => {
  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
  });

  it("returns em dash for null, undefined, empty, and invalid", () => {
    expect(formatEventDate(null)).toBe("—");
    expect(formatEventDate(undefined)).toBe("—");
    expect(formatEventDate("")).toBe("—");
    expect(formatEventDate("not-a-date")).toBe("—");
  });

  it("formats UTC midnight as medium en-US date", () => {
    expect(formatEventDate("2026-06-22T00:00:00Z")).toBe("Jun 22, 2026");
  });

  it("keeps Copilot UTC-midnight stamps on that UTC civil date in US zones", () => {
    setDashboardTimezone("America/New_York");
    expect(formatEventDate("2026-06-22T00:00:00Z")).toBe("Jun 22, 2026");
  });
});

describe("formatLongUsDate", () => {
  it("returns em dash for invalid Date", () => {
    expect(formatLongUsDate(new Date(Number.NaN))).toBe("—");
  });

  it("formats June 15, 2024 in en-US long form", () => {
    expect(formatLongUsDate(new Date(2024, 5, 15))).toMatch(/June\s+15,\s+2024/);
  });
});

describe("formatMediumUsDate", () => {
  it("returns em dash for empty and invalid values", () => {
    expect(formatMediumUsDate(null)).toBe("—");
    expect(formatMediumUsDate("")).toBe("—");
    expect(formatMediumUsDate("not-a-date")).toBe("—");
  });

  it("formats a local date in en-US medium form", () => {
    expect(formatMediumUsDate(new Date(2024, 2, 15))).toBe("Mar 15, 2024");
  });
});

describe("formatScore", () => {
  it("returns em dash for null and non-finite", () => {
    expect(formatScore(null)).toBe("—");
    expect(formatScore(Number.NaN)).toBe("—");
  });

  it("formats a score out of 10", () => {
    expect(formatScoreValue(7.4)).toBe("7.4");
    expect(formatScore(7.4)).toBe("7.4/10");
  });
});

describe("getEventActorLabel", () => {
  it("returns email when user has email", () => {
    const event = { user: { email: "alice@example.com" }, attribution: "user" };
    expect(getEventActorLabel(event)).toBe("alice@example.com");
  });

  it('returns "Organization" for organization attribution without user', () => {
    const event = { user: null, attribution: "organization" };
    expect(getEventActorLabel(event)).toBe("Organization");
  });

  it('returns "Pooled" for pooled attribution without user', () => {
    const event = { user: null, attribution: "pooled" };
    expect(getEventActorLabel(event)).toBe("Pooled");
  });

  it('returns "Service" for service attribution', () => {
    const event = { user: null, attribution: "service" };
    expect(getEventActorLabel(event)).toBe("Service");
  });

  it('returns "Unattributed" for unattributed attribution without user (AIX-861)', () => {
    const event = { user: null, attribution: "unattributed" };
    expect(getEventActorLabel(event)).toBe("Unattributed");
  });

  it('returns "-" for unknown attribution', () => {
    const event = { user: null, attribution: "unknown" };
    expect(getEventActorLabel(event)).toBe("-");
  });

  it('returns "-" when attribution is missing', () => {
    const event = { user: null };
    expect(getEventActorLabel(event)).toBe("-");
  });

  it("prefers user email over attribution label", () => {
    const event = { user: { email: "bob@example.com" }, attribution: "organization" };
    expect(getEventActorLabel(event)).toBe("bob@example.com");
  });

  it('returns "-" for unrecognized attribution value', () => {
    const event = { user: null, attribution: "something_else" };
    expect(getEventActorLabel(event)).toBe("-");
  });
});

describe("formatTimeAgoLong", () => {
  it("returns em dash for null, undefined, empty, and invalid", () => {
    expect(formatTimeAgoLong(null)).toBe("—");
    expect(formatTimeAgoLong(undefined)).toBe("—");
    expect(formatTimeAgoLong("")).toBe("—");
    expect(formatTimeAgoLong("not-a-date")).toBe("—");
  });

  it("returns long-form relative times", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-26T12:00:00Z"));
    expect(formatTimeAgoLong("2026-01-26T11:59:50Z")).toBe("just now");
    expect(formatTimeAgoLong("2026-01-26T11:55:00Z")).toBe("5 minutes ago");
    expect(formatTimeAgoLong("2026-01-26T10:00:00Z")).toBe("2 hours ago");
    expect(formatTimeAgoLong("2026-01-19T12:00:00Z")).toBe("7 days ago");
    vi.useRealTimers();
  });
});

describe("EventAttribution", () => {
  it("has the expected values", () => {
    expect(EventAttribution.USER).toBe("user");
    expect(EventAttribution.ORGANIZATION).toBe("organization");
    expect(EventAttribution.SERVICE).toBe("service");
    expect(EventAttribution.UNATTRIBUTED).toBe("unattributed");
    expect(EventAttribution.UNKNOWN).toBe("unknown");
  });
});

describe("formatScoreValue", () => {
  it("omits decimals for whole scores", () => {
    expect(formatScoreValue(5)).toBe("5");
  });

  it("keeps one decimal for fractional scores", () => {
    expect(formatScoreValue(7.4)).toBe("7.4");
  });
});

describe("formatPromptScore", () => {
  it("renders whole scores as N/10 to match Figma Personal KPI", () => {
    expect(formatPromptScore(5)).toBe("5/10");
  });

  it("keeps one decimal for fractional scores", () => {
    expect(formatPromptScore(7.4)).toBe("7.4/10");  });
});

describe("formatSyncDuration", () => {
  it("returns em dash for null, undefined, and non-finite", () => {
    expect(formatSyncDuration(null)).toBe("—");
    expect(formatSyncDuration(undefined)).toBe("—");
    expect(formatSyncDuration(Number.NaN)).toBe("—");
  });

  it("formats milliseconds to one-decimal seconds", () => {
    expect(formatSyncDuration(1420)).toBe("1.4s");
    expect(formatSyncDuration(0)).toBe("0.0s");
  });
});

describe("formatSignedPercent", () => {
  it("rounds to a whole percent and always shows the sign", () => {
    expect(formatSignedPercent(-16.5)).toBe("-17%");
    expect(formatSignedPercent(-32.2)).toBe("-32%");
    expect(formatSignedPercent(8)).toBe("+8%");
  });

  it("prints zero without a sign", () => {
    expect(formatSignedPercent(0.3)).toBe("0%");
    expect(formatSignedPercent(-0.4)).toBe("0%");
  });
});

describe("formatCountdown", () => {
  it("formats remaining milliseconds as m:ss, rounding partial seconds up", () => {
    expect(formatCountdown(900_000)).toBe("15:00");
    expect(formatCountdown(61_000)).toBe("1:01");
    expect(formatCountdown(59_001)).toBe("1:00");
    expect(formatCountdown(5_000)).toBe("0:05");
  });

  it("returns 0:00 for zero, negative and non-finite values", () => {
    expect(formatCountdown(0)).toBe("0:00");
    expect(formatCountdown(-1000)).toBe("0:00");
    expect(formatCountdown(Number.NaN)).toBe("0:00");
  });
});

describe("Aixle Flow unknowns (FLOW-140)", () => {
  it("formatTokenCount returns — for null and undefined, but 0 for a known zero", () => {
    expect(formatTokenCount(null)).toBe("—");
    expect(formatTokenCount(undefined)).toBe("—");
    expect(formatTokenCount(0)).toBe("0");
    expect(formatTokenCount(1500)).toBe("1.5K");
  });

  it("formatCostOrUnknown returns — for a NULL cost, never $0.00", () => {
    expect(formatCostOrUnknown(null)).toBe("—");
    expect(formatCostOrUnknown(undefined)).toBe("—");
    expect(formatCostOrUnknown(0)).toBe("$0.00");
    expect(formatCostOrUnknown(1.5)).toBe("$1.50");
  });

  it("labels untracked rows Untracked, not Unattributed", () => {
    expect(getEventActorLabel({ attribution: "untracked" })).toBe("Untracked");
    expect(getEventActorLabel({ attribution: "unattributed" })).toBe("Unattributed");
  });

  it("labels the cost bases", () => {
    expect(COST_BASIS_LABELS).toEqual({ reported: "Reported", estimated: "Estimated", credit_based: "Credit-based" });
    expect(getCostBasisLabel("credit_based")).toBe("Credit-based");
    expect(getCostBasisLabel(null)).toBeNull();
    expect(getCostBasisLabel("unknown")).toBeNull();
  });

  it("breaks cost down by basis, folding unknown into Estimated and omitting zero parts", () => {
    expect(formatCostBasisBreakdown({ reported: 10, estimated: 2, credit_based: 0, unknown: 3 })).toEqual([
      "Reported $10.00",
      "Estimated $5.00",
    ]);
    expect(formatCostBasisBreakdown(undefined)).toEqual([]);
  });
});

describe("formatMonthLabel", () => {
  it("labels a YYYY-MM bucket by its own month, not shifted by the local zone", () => {
    expect(formatMonthLabel("2026-01")).toBe("Jan");
    expect(formatMonthLabel("2026-10")).toBe("Oct");
  });

  it("adds a two-digit year when asked", () => {
    expect(formatMonthLabel("2025-12", true)).toBe("Dec 25");
  });

  it("returns an em dash for malformed input", () => {
    expect(formatMonthLabel("2026-13")).toBe("—");
    expect(formatMonthLabel("nope")).toBe("—");
    expect(formatMonthLabel(undefined)).toBe("—");
  });
});
