// AIX-750 AC 6: the *browser* runs at America/Los_Angeles while the dashboard zone
// is UTC. A bucket the API returns as 2026-08-25 must read "Aug 25" (the pre-fix
// `new Date("2026-08-25").toLocaleDateString()` rendered "Aug 24" here).
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { screen } from "@testing-library/react";
import { render } from "@/test/utils";
import { ActivityHeatmap } from "./ActivityHeatmap";
import { WeeklyToolUsageChart } from "./WeeklyToolUsageChart";
import { DEFAULT_DASHBOARD_TIMEZONE, setDashboardTimezone } from "@/lib/display-timezone";

vi.mock("recharts", () => ({
  ResponsiveContainer: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
  BarChart: ({ data }: { data: { dateLabel: string }[] }) => (
    <ul data-testid="axis">
      {data.map((d) => (
        <li key={d.dateLabel}>{d.dateLabel}</li>
      ))}
    </ul>
  ),
  Bar: () => null,
  CartesianGrid: () => null,
  XAxis: () => null,
  YAxis: () => null,
  Legend: () => null,
  Tooltip: () => null,
}));

const mockUseDailyByTool = vi.fn();
vi.mock("@/hooks/useApi", () => ({
  useDailyByTool: (...a: unknown[]) => mockUseDailyByTool(...a),
  useMemberDailyByTool: () => ({ data: undefined, isLoading: false, isError: false, refetch: vi.fn() }),
  useMemberDailyByModel: () => ({ data: undefined, isLoading: false, isError: false, refetch: vi.fn() }),
  useDailyByModel: () => ({ data: undefined, isLoading: false, isError: false, refetch: vi.fn() }),
}));

const originalTz = process.env.TZ;

describe("browser at America/Los_Angeles, dashboard zone UTC", () => {
  beforeAll(() => {
    process.env.TZ = "America/Los_Angeles";
  });
  afterAll(() => {
    if (originalTz === undefined) delete process.env.TZ;
    else process.env.TZ = originalTz;
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
  });
  beforeEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
  });

  it("sanity: the process really runs in Los Angeles", () => {
    expect(new Date("2026-08-25").toLocaleDateString("en-US", { month: "short", day: "numeric" })).toBe("Aug 24");
  });

  it("chart axis / tooltip label (dateLabel) for 2026-08-25 starts at Aug 25", () => {
    mockUseDailyByTool.mockReturnValue({
      data: { tools: ["cursor"], data: [{ date: "2026-08-25", cursor: 3 }], period: "week" },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" externalPeriod={{ type: "month", value: "2026-08" }} />);
    expect(screen.getByTestId("axis")).toHaveTextContent("Aug 25 - 31");
  });

  it("heatmap tooltip/label for 2026-08-25 reads Aug 25, 2026 (Tuesday)", () => {
    render(<ActivityHeatmap data={[{ date: "2026-08-25", count: 4 }]} />);
    const cell = screen.getByLabelText(/Aug 25, 2026/);
    expect(cell).toBeInTheDocument();
    expect(screen.queryByLabelText(/Aug 24, 2026.*4/)).not.toBeInTheDocument();
  });
});
