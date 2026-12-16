import type { DashboardPeriod } from "@/lib/types";
import type { MemberPeriod } from "@/components/dashboard/memberPeriods";
import { addCivilDays, formatBucketDate } from "@/lib/display-timezone";

export function formatDateLabel(dateStr: string, granularity: "month" | "day"): string {
  if (granularity === "month") {
    return formatBucketDate(dateStr, { month: "short", year: "numeric" });
  }
  return formatBucketDate(dateStr, { month: "short", day: "numeric" });
}

/** 7d / 1y / other range labels for date-only stats buckets. Never `new Date(dateOnly)`. */
export function bucketGroupLabel(dateOnly: string, timeRange: string): string {
  if (timeRange === "7d") return formatBucketDate(dateOnly, { weekday: "short" });
  if (timeRange === "1y") return formatBucketDate(dateOnly, { month: "short" });
  return formatBucketDate(dateOnly, { month: "short", day: "numeric" });
}

/**
 * Recharts XAxis interval: force every label only for a short series (7d).
 * Denser windows (30d) use preserveStartEnd so day labels do not collide.
 */
export function chartTickInterval(pointCount: number): 0 | "preserveStartEnd" {
  return pointCount <= 7 ? 0 : "preserveStartEnd";
}

/** Mon-start week bucket → "Jul 6 - 12" or "Jun 29 - Jul 5" when the week crosses months. */
export function formatWeekRange(dateStr: string): string {
  const endStr = addCivilDays(dateStr, 6);
  const startMonth = formatBucketDate(dateStr, { month: "short" });
  const endMonth = formatBucketDate(endStr, { month: "short" });
  const startDay = formatBucketDate(dateStr, { day: "numeric" });
  const endDay = formatBucketDate(endStr, { day: "numeric" });

  if (startMonth === endMonth) {
    return `${startMonth} ${startDay} - ${endDay}`;
  }
  return `${startMonth} ${startDay} - ${endMonth} ${endDay}`;
}

export function formatLocalDate(date: Date): string {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;
}

/** Last N points, clamped to elapsed calendar days when data is a full month series. */
export function sliceCostTrendWindow<T extends { date: string }>(
  data: T[],
  windowDays: number,
  opts: { monthScoped: boolean; today?: Date } = { monthScoped: false }
): T[] {
  if (!opts.monthScoped) return data.slice(-windowDays);

  const todayStr = formatLocalDate(opts.today ?? new Date());
  return data.filter((d) => d.date <= todayStr).slice(-windowDays);
}

export function currentMonth(): string {
  const now = new Date();
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}`;
}

export function isCurrentMonth(value: string): boolean {
  return value === currentMonth();
}

export function projectScopeLabel(
  projectId: string | undefined,
  projects: { id: string; name: string }[] | undefined,
  noun: string
): string | undefined {
  if (!projectId) return undefined;
  if (projectId === "none") return `${noun} not assigned to a project`;
  const name = projects?.find((p) => p.id === projectId)?.name;
  return name ? `${noun} for ${name}` : `${noun} for the selected project`;
}

export function getLast12Months(): { value: string; label: string }[] {
  const months: { value: string; label: string }[] = [];
  const now = new Date();
  for (let i = 0; i < 12; i++) {
    const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
    months.push({
      value: `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`,
      label: d.toLocaleDateString("en-US", { month: "long", year: "numeric" }),
    });
  }
  return months;
}

const MEMBER_PERIOD_DAYS: Record<Exclude<MemberPeriod, "all_time">, number> = {
  "7d": 7,
  "30d": 30,
  "90d": 90,
};

/**
 * BillingController#range defaults omitted dates to last 30 days — never unbounded.
 * Send a far-past start so Personal "All Time" is not silently billed as 30 days.
 */
export const ALL_TIME_BILLING_START = "2010-01-01";

/**
 * Converts a MemberPeriod shorthand to ISO 8601 start/end dates for the billing API.
 */
export function memberPeriodToDateRange(period: MemberPeriod): { start: string; end: string } {
  const end = new Date();
  if (period === "all_time") {
    return { start: ALL_TIME_BILLING_START, end: formatLocalDate(end) };
  }
  const days = MEMBER_PERIOD_DAYS[period];
  const start = new Date(end);
  start.setDate(start.getDate() - days);
  return {
    start: formatLocalDate(start),
    end: formatLocalDate(end),
  };
}

/**
 * Convert a dashboard period into the inclusive date range the /events endpoint
 * accepts (start_date / end_date, YYYY-MM-DD). all_time → no bounds. Mirrors the
 * month window the stats endpoints compute server-side so Recent Activity matches
 * the stats cards.
 */
export function periodToDateRange(
  period: DashboardPeriod
): { start_date?: string; end_date?: string } {
  if (period.type !== "month") return {};
  const [year, month] = period.value.split("-").map(Number);
  // Day 0 of the next month == last calendar day of this month.
  const lastDay = new Date(year, month, 0).getDate();
  return {
    start_date: `${period.value}-01`,
    end_date: `${period.value}-${String(lastDay).padStart(2, "0")}`,
  };
}
