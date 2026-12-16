import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { cn, formatDistanceToNow, formatCurrency, formatNumber, formatLocalDate, getInitials, avatarFallbackClass, organizationMemberUserId, parseGitRemoteUrl, humanizeToolName, hasCuratedToolLabel } from "./utils";

describe("cn", () => {
  it("should merge class names", () => {
    expect(cn("px-2", "py-1")).toBe("px-2 py-1");
  });

  it("should handle conditional classes", () => {
    const isAdded = true;
    const isNotAdded = false;
    expect(cn("base", isAdded && "added", isNotAdded && "not-added")).toBe("base added");
  });

  it("should merge tailwind classes correctly", () => {
    expect(cn("px-2 px-4")).toBe("px-4");
    expect(cn("bg-red-500", "bg-blue-500")).toBe("bg-blue-500");
  });
});

describe("formatLocalDate", () => {
  const originalTz = process.env.TZ;

  afterEach(() => {
    process.env.TZ = originalTz;
    vi.useRealTimers();
  });

  it("uses the user's local calendar day, not UTC (regression for AIX-498)", () => {
    // User at UTC+4 (Asia/Dubai, no DST): local wall-clock is July 2 00:30,
    // but the same instant is still July 1 in UTC.
    process.env.TZ = "Asia/Dubai";
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-07-01T20:30:00Z"));

    expect(formatLocalDate(new Date())).toBe("2026-07-02");
  });

  it("pads single-digit month and day", () => {
    process.env.TZ = "UTC";
    expect(formatLocalDate(new Date("2026-01-05T12:00:00Z"))).toBe("2026-01-05");
  });
});

describe("formatDistanceToNow", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-26T12:00:00Z"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('should return "just now" for recent times', () => {
    const now = new Date();
    const tenSecondsAgo = new Date(now.getTime() - 10 * 1000);
    expect(formatDistanceToNow(tenSecondsAgo)).toBe("just now");
  });

  it("should return minutes for times within an hour", () => {
    const now = new Date();
    const fiveMinutesAgo = new Date(now.getTime() - 5 * 60 * 1000);
    expect(formatDistanceToNow(fiveMinutesAgo)).toBe("5m ago");
  });

  it("should return hours for times within a day", () => {
    const now = new Date();
    const twoHoursAgo = new Date(now.getTime() - 2 * 60 * 60 * 1000);
    expect(formatDistanceToNow(twoHoursAgo)).toBe("2h ago");
  });

  it("returns days for times up to 13 days old", () => {
    const now = new Date();
    const threeDaysAgo = new Date(now.getTime() - 3 * 24 * 60 * 60 * 1000);
    expect(formatDistanceToNow(threeDaysAgo)).toBe("3d ago");
  });

  it("returns days for events 7–13 days old (AIX-749)", () => {
    const now = new Date();
    // 7 days — was "1w ago", should be "7d ago"
    expect(
      formatDistanceToNow(new Date(now.getTime() - 7 * 24 * 60 * 60 * 1000))
    ).toBe("7d ago");
    // 13 days — was "1w ago", should be "13d ago"
    expect(
      formatDistanceToNow(new Date(now.getTime() - 13 * 24 * 60 * 60 * 1000))
    ).toBe("13d ago");
  });

  it("returns 2w ago at exactly 14 days (AIX-749 boundary)", () => {
    const now = new Date();
    expect(
      formatDistanceToNow(new Date(now.getTime() - 14 * 24 * 60 * 60 * 1000))
    ).toBe("2w ago");
  });

  it("returns 13d ago at 13 days 23h 59m (just below 14d boundary)", () => {
    const now = new Date();
    const almostFourteen =
      now.getTime() - (14 * 24 * 60 * 60 * 1000 - 60 * 1000); // 14d − 1min
    expect(formatDistanceToNow(new Date(almostFourteen))).toBe("13d ago");
  });

  it("should return weeks for times within a month", () => {
    const now = new Date();
    const twoWeeksAgo = new Date(now.getTime() - 14 * 24 * 60 * 60 * 1000);
    expect(formatDistanceToNow(twoWeeksAgo)).toBe("2w ago");
  });

  it("should return days for 7–13 day old dates (not weeks)", () => {
    const now = new Date();
    const tenDaysAgo = new Date(now.getTime() - 10 * 24 * 60 * 60 * 1000);
    expect(formatDistanceToNow(tenDaysAgo)).toBe("10d ago");
  });

  it("should accept string dates", () => {
    expect(formatDistanceToNow("2026-01-26T11:55:00Z")).toBe("5m ago");
  });

  it("includes year when the date is in a previous calendar year", () => {
    vi.setSystemTime(new Date("2026-09-07T12:00:00Z"));
    expect(formatDistanceToNow("2025-12-01T12:00:00Z")).toBe("Dec 1, 2025");
  });

  it("omits year for calendar dates in the current year", () => {
    vi.setSystemTime(new Date("2026-09-07T12:00:00Z"));
    expect(formatDistanceToNow("2026-03-01T12:00:00Z")).toBe("Mar 1");
  });
});

describe("formatCurrency", () => {
  it("should format currency with 2 decimal places", () => {
    expect(formatCurrency(100)).toBe("$100.00");
    expect(formatCurrency(99.99)).toBe("$99.99");
    expect(formatCurrency(1234.567)).toBe("$1,234.57");
  });

  it("should handle zero", () => {
    expect(formatCurrency(0)).toBe("$0.00");
  });

  it("should handle large numbers", () => {
    expect(formatCurrency(1000000)).toBe("$1,000,000.00");
  });
});

describe("formatNumber", () => {
  it("should format numbers with thousand separators", () => {
    expect(formatNumber(1000)).toBe("1,000");
    expect(formatNumber(1000000)).toBe("1,000,000");
    expect(formatNumber(12345678)).toBe("12,345,678");
  });

  it("should handle small numbers", () => {
    expect(formatNumber(0)).toBe("0");
    expect(formatNumber(42)).toBe("42");
  });
});

describe("getInitials", () => {
  it("returns first letters of each word in a full name", () => {
    expect(getInitials("Alice Johnson")).toBe("AJ");
  });

  it("caps at 2 characters for names with 3+ words", () => {
    expect(getInitials("Alice Marie Johnson")).toBe("AM");
  });

  it("returns a single uppercase letter for a one-word name", () => {
    expect(getInitials("Alice")).toBe("A");
  });

  it("uppercases lowercase input", () => {
    expect(getInitials("alice johnson")).toBe("AJ");
  });

  it("handles extra spaces between words", () => {
    expect(getInitials("Alice  Johnson")).toBe("AJ");
  });

  it("falls back to 2 chars of email prefix when name is absent", () => {
    expect(getInitials(undefined, "bob@example.com")).toBe("BO");
  });

  it("falls back to email when name is null", () => {
    expect(getInitials(null, "carol@example.com")).toBe("CA");
  });

  it("returns U when both name and email are absent", () => {
    expect(getInitials()).toBe("U");
  });

  it("uppercases email-derived initials", () => {
    expect(getInitials(undefined, "zara@example.com")).toBe("ZA");
  });
});

describe("avatarFallbackClass", () => {
  it("returns a solid chart-token class", () => {
    expect(avatarFallbackClass("Alice Johnson")).toMatch(/^bg-chart-\d text-white$/);
  });

  it("is stable for the same seed", () => {
    expect(avatarFallbackClass("Alice")).toBe(avatarFallbackClass("Alice"));
  });
});

describe("organizationMemberUserId", () => {
  it("falls back to nested user.id when top-level ids are absent", () => {
    expect(
      organizationMemberUserId({
        id: "om-1",
        role: "member",
        user: { id: "user-ana", email: "ana@example.com" },
      })
    ).toBe("user-ana");
  });

  it("prefers userId when present", () => {
    expect(organizationMemberUserId({ userId: "explicit-id", user: { id: "nested" } })).toBe(
      "explicit-id"
    );
  });
});

describe("getInitials", () => {
  it("returns first letters of each word in a full name", () => {
    expect(getInitials("Alice Johnson")).toBe("AJ");
  });

  it("caps at 2 characters for names with 3+ words", () => {
    expect(getInitials("Alice Marie Johnson")).toBe("AM");
  });

  it("returns a single uppercase letter for a one-word name", () => {
    expect(getInitials("Alice")).toBe("A");
  });

  it("falls back to 2 chars of email prefix when name is absent", () => {
    expect(getInitials(undefined, "bob@example.com")).toBe("BO");
  });

  it("returns U when both name and email are absent", () => {
    expect(getInitials()).toBe("U");
  });
});

describe("avatarFallbackClass", () => {
  it("defaults to a solid chart fill", () => {
    expect(avatarFallbackClass("Alice")).toMatch(/bg-chart-\d text-white/);
  });

  it("returns muted grey when tone is muted", () => {
    expect(avatarFallbackClass("Alice", "muted")).toBe("bg-muted text-muted-foreground");
  });

  it("is stable for the same seed in chart tone", () => {
    expect(avatarFallbackClass("Alice")).toBe(avatarFallbackClass("Alice"));
  });
});

describe("parseGitRemoteUrl", () => {
  it("parses https remotes", () => {
    expect(parseGitRemoteUrl("https://github.com/org/repo.git")).toEqual({
      name: "repo",
      fullName: "org/repo",
    });
  });

  it("parses scp-like ssh remotes", () => {
    expect(parseGitRemoteUrl("git@github.com:org/repo.git")).toEqual({
      name: "repo",
      fullName: "org/repo",
    });
  });

  it("handles nested group paths and trailing slashes", () => {
    expect(parseGitRemoteUrl("https://gitlab.com/group/sub/repo/")).toEqual({
      name: "repo",
      fullName: "sub/repo",
    });
  });

  it("returns null for values without a repo path", () => {
    expect(parseGitRemoteUrl("not-a-url")).toBeNull();
    expect(parseGitRemoteUrl("   ")).toBeNull();
  });
});

describe("humanizeToolName — AIX-631 label fixes", () => {
  it('maps bedrock_api to "Amazon Bedrock"', () => {
    expect(humanizeToolName("bedrock_api")).toBe("Amazon Bedrock");
  });

  it('maps custom to "Custom"', () => {
    expect(humanizeToolName("custom")).toBe("Custom");
  });

  it("hasCuratedToolLabel returns true for bedrock_api", () => {
    expect(hasCuratedToolLabel("bedrock_api")).toBe(true);
  });
});
