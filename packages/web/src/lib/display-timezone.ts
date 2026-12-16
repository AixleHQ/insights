export const DEFAULT_DASHBOARD_TIMEZONE = "UTC";

export const CURATED_DASHBOARD_TIMEZONES = [
  "UTC",
  "America/New_York",
  "America/Chicago",
  "America/Denver",
  "America/Los_Angeles",
  "America/Montevideo",
  "Europe/London",
  "Europe/Berlin",
  "Europe/Kyiv",
  "Asia/Tokyo",
] as const;

let dashboardTimezone = DEFAULT_DASHBOARD_TIMEZONE;

const DATE_ONLY_PATTERN = /^(\d{4})-(\d{2})-(\d{2})$/;

export function isValidIanaTimeZone(tz: string): boolean {
  try {
    Intl.DateTimeFormat(undefined, { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

export function resolveDashboardTimezone(tz: string | null | undefined): string {
  if (typeof tz !== "string" || tz.trim() === "") return DEFAULT_DASHBOARD_TIMEZONE;
  return isValidIanaTimeZone(tz) ? tz : DEFAULT_DASHBOARD_TIMEZONE;
}

export function setDashboardTimezone(tz: string): void {
  dashboardTimezone = resolveDashboardTimezone(tz);
}

export function getDashboardTimezone(): string {
  return dashboardTimezone;
}

/** dateOnly is `YYYY-MM-DD` from stats/chart APIs. Never `new Date(dateOnly)`. */
export function formatBucketDate(
  dateOnly: string,
  options: Intl.DateTimeFormatOptions,
  timeZone?: string,
): string {
  const match = DATE_ONLY_PATTERN.exec(dateOnly);
  if (!match) {
    throw new Error(`Invalid date-only string: ${dateOnly}`);
  }

  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const date = new Date(Date.UTC(year, month - 1, day, 12));
  const zone = timeZone ?? getDashboardTimezone();

  return new Intl.DateTimeFormat("en-US", { ...options, timeZone: zone }).format(date);
}

function parseDateOnly(dateOnly: string): { year: number; month: number; day: number } {
  const match = DATE_ONLY_PATTERN.exec(dateOnly);
  if (!match) {
    throw new Error(`Invalid date-only string: ${dateOnly}`);
  }
  return { year: Number(match[1]), month: Number(match[2]), day: Number(match[3]) };
}

/** Add N civil days to a YYYY-MM-DD bucket key using UTC calendar arithmetic. */
export function addCivilDays(dateOnly: string, days: number): string {
  const { year, month, day } = parseDateOnly(dateOnly);
  const utc = new Date(Date.UTC(year, month - 1, day + days));
  const yyyy = utc.getUTCFullYear();
  const mm = String(utc.getUTCMonth() + 1).padStart(2, "0");
  const dd = String(utc.getUTCDate()).padStart(2, "0");
  return `${yyyy}-${mm}-${dd}`;
}

/** Gregorian weekday of a YYYY-MM-DD key (0 = Sunday). Independent of dashboard tz. */
export function civilWeekday(dateOnly: string): number {
  const { year, month, day } = parseDateOnly(dateOnly);
  return new Date(Date.UTC(year, month - 1, day, 12)).getUTCDay();
}

// --- Full IANA timezone list (browser-native, ~600 zones) ---

const ALL_IANA_TIMEZONES: readonly string[] = (() => {
  if (typeof Intl.supportedValuesOf === "function") {
    const zones = Intl.supportedValuesOf("timeZone") as string[];
    return zones.includes("UTC") ? zones : ["UTC", ...zones];
  }
  return [...CURATED_DASHBOARD_TIMEZONES];
})();

export function getAllTimezones(): readonly string[] {
  return ALL_IANA_TIMEZONES;
}

/** Returns "UTC+2", "UTC-7", "UTC+0", etc. for a given IANA timezone. */
export function getUtcOffsetLabel(tz: string): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: tz,
    timeZoneName: "shortOffset",
  }).formatToParts(new Date());
  const tzName = parts.find((p) => p.type === "timeZoneName")?.value ?? "GMT";
  return tzName.replace("GMT", "UTC").replace(/^UTC$/, "UTC+0");
}

/**
 * Filter the full timezone list by query string.
 * Matches: IANA name, city segment (last part, underscores as spaces), UTC offset label.
 */
export function filterTimezones(query: string, list: readonly string[] = ALL_IANA_TIMEZONES): string[] {
  const q = query.trim().toLowerCase();
  if (!q) return list as string[];
  return (list as string[]).filter((tz) => {
    const lower = tz.toLowerCase();
    const city = (tz.split("/").pop() ?? "").toLowerCase().replace(/_/g, " ");
    const offset = getUtcOffsetLabel(tz).toLowerCase();
    return lower.includes(q) || city.includes(q) || offset.includes(q);
  });
}

/** Today's YYYY-MM-DD in the dashboard timezone (not UTC `toISOString`). */
export function civilToday(timeZone?: string): string {
  const zone = timeZone ?? getDashboardTimezone();
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: zone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const year = parts.find((part) => part.type === "year")?.value;
  const month = parts.find((part) => part.type === "month")?.value;
  const day = parts.find((part) => part.type === "day")?.value;
  if (!year || !month || !day) {
    throw new Error("Unable to resolve civil date");
  }
  return `${year}-${month}-${day}`;
}

/**
 * Date presets resolve to civil dates in the dashboard (organization) timezone,
 * the same zone sent to the API as `tz` (AIX-498 / AIX-750).
 * "Today" is the current civil date in that zone — at UTC+2 just past local
 * midnight with a UTC org it is still the org's previous day. Weeks start Monday.
 * No `Date` arithmetic: only civil-date helpers.
 */
export function getDatePreset(preset: "today" | "yesterday" | "this_week" | "this_month") {
  const today = civilToday();
  switch (preset) {
    case "today":
      return { from: today, to: today };
    case "yesterday": {
      const y = addCivilDays(today, -1);
      return { from: y, to: y };
    }
    case "this_week": {
      const weekday = civilWeekday(today);
      return { from: addCivilDays(today, -(weekday === 0 ? 6 : weekday - 1)), to: today };
    }
    case "this_month":
      return { from: `${today.slice(0, 8)}01`, to: today };
  }
}
