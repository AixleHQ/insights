import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { WeeklyToolUsageChart } from "./WeeklyToolUsageChart";

const mockUseDailyByTool = vi.fn();
const mockUseMemberDailyByTool = vi.fn();
const mockUseDailyByModel = vi.fn();
const mockUseMemberDailyByModel = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useDailyByTool: (...a: unknown[]) => mockUseDailyByTool(...a),
  useMemberDailyByTool: (...a: unknown[]) => mockUseMemberDailyByTool(...a),
  useDailyByModel: (...a: unknown[]) => mockUseDailyByModel(...a),
  useMemberDailyByModel: (...a: unknown[]) => mockUseMemberDailyByModel(...a),
}));

const emptyQuery = (data: unknown) => ({ data, isLoading: false, isError: false, refetch: vi.fn() });

describe("WeeklyToolUsageChart — Team dashboard", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUseDailyByTool.mockReturnValue({
      data: {
        tools: ["cursor", "claude_code"],
        data: [
          { date: "2026-03-01", cursor: 10, claude_code: 5 },
          { date: "2026-03-08", cursor: 20, claude_code: 8 },
        ],
        period: "week",
      },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    mockUseDailyByModel.mockReturnValue({
      data: { models: [], data: [] },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    mockUseMemberDailyByTool.mockReturnValue({
      data: { tools: [], data: [], period: "week" },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
  });

  it("requests weekly tool buckets and shows the weekly usage title", () => {
    render(
      <WeeklyToolUsageChart
        orgId="org-1"
        externalPeriod={{ type: "month", value: "2026-03" }}
      />
    );

    expect(mockUseDailyByTool).toHaveBeenCalledWith(
      "org-1",
      expect.objectContaining({ period: "week", month: "2026-03" })
    );
    expect(screen.getByText("Weekly Usage")).toBeInTheDocument();
    // Week-range x-axis labels are covered by formatWeekRange unit tests;
    // Recharts ticks often do not paint in jsdom (0×0 container).
    expect(screen.queryByText(/Week \d/)).not.toBeInTheDocument();
  });
});

describe("WeeklyToolUsageChart — Figma chart chrome (AIX-877)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUseDailyByModel.mockReturnValue({ data: { models: [], data: [] }, isLoading: false, isError: false, refetch: vi.fn() });
    mockUseMemberDailyByTool.mockReturnValue({ data: { tools: [], data: [], period: "week" }, isLoading: false, isError: false, refetch: vi.fn() });
  });

  it("keeps the three largest series and folds the rest into Other in the legend", () => {
    mockUseDailyByTool.mockReturnValue({
      data: {
        tools: ["windsurf", "cursor", "claude_code", "bedrock", "codex"],
        data: [{ date: "2026-03-01", windsurf: 1, cursor: 30, claude_code: 50, bedrock: 20, codex: 2 }],
        period: "week",
      },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" />);
    const legend = screen.getAllByRole("listitem").map((li) => li.textContent);
    expect(legend).toEqual(["Claude Code", "Cursor", "Bedrock", "Other"]);
  });

  it("keeps the server's Other bucket last in the legend even when it is larger", () => {
    mockUseDailyByTool.mockReturnValue({
      data: {
        tools: ["cursor", "Other", "claude_code"],
        data: [{ date: "2026-03-01", cursor: 10, Other: 40, claude_code: 5 }],
        period: "week",
      },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" />);
    const legend = screen.getAllByRole("listitem").map((li) => li.textContent);
    expect(legend).toEqual(["Cursor", "Claude Code", "Other"]);
  });

  it("does not fold when there are four series or fewer", () => {
    mockUseDailyByTool.mockReturnValue({
      data: {
        tools: ["cursor", "claude_code"],
        data: [{ date: "2026-03-01", cursor: 10, claude_code: 5 }],
        period: "week",
      },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" />);
    expect(screen.queryByText("Other")).not.toBeInTheDocument();
  });

  it("shows the empty state, not a bare legend, when every week is zero", () => {
    mockUseDailyByTool.mockReturnValue({
      data: { tools: ["other"], data: [{ date: "2026-03-01", other: 0 }, { date: "2026-03-08" }], period: "week" },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" />);
    expect(screen.getByText("No data for this period.")).toBeInTheDocument();
    expect(screen.queryAllByRole("listitem")).toHaveLength(0);
  });

  it("drops its own header on full-screen pages", () => {
    mockUseDailyByTool.mockReturnValue({ data: { tools: [], data: [], period: "week" }, isLoading: false, isError: false, refetch: vi.fn() });
    render(<WeeklyToolUsageChart orgId="org-1" hideHeader />);
    expect(screen.queryByText("Weekly Usage")).not.toBeInTheDocument();
  });
  it("labels the model legend with display names, not raw IDs", () => {
    mockUseDailyByTool.mockReturnValue({ data: { tools: [], data: [], period: "week" }, isLoading: false, isError: false, refetch: vi.fn() });
    mockUseDailyByModel.mockReturnValue({
      data: {
        models: ["claude-opus-5-5", "anthropic/claude-sonnet-4.5"],
        data: [{ date: "2026-03-01", "claude-opus-5-5": 5, "anthropic/claude-sonnet-4.5": 3 }],
        period: "week",
      },
      isLoading: false,
      isError: false,
      refetch: vi.fn(),
    });
    render(<WeeklyToolUsageChart orgId="org-1" groupBy="model" />);
    expect(screen.getByText("Claude Opus 5.5")).toBeInTheDocument();
    expect(screen.getByText("Claude Sonnet 4.5")).toBeInTheDocument();
    expect(screen.queryByText("claude-opus-5-5")).not.toBeInTheDocument();
  });
});

describe("WeeklyToolUsageChart — Personal dashboard (Figma Personal View)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUseDailyByTool.mockReturnValue(emptyQuery({ tools: [], data: [], period: "week" }));
    mockUseDailyByModel.mockReturnValue(emptyQuery({ models: [], data: [] }));
    mockUseMemberDailyByTool.mockReturnValue(
      emptyQuery({ tools: ["cursor", "Other"], data: [{ date: "2026-11-02", cursor: 4, Other: 1 }], period: "week" })
    );
    mockUseMemberDailyByModel.mockReturnValue(
      emptyQuery({ models: ["gpt-5", "Other"], data: [{ date: "2026-11-02", "gpt-5": 3, Other: 0 }] })
    );
  });

  it("titles the card Usage by tool with the page's event total and period, no month picker", () => {
    render(<WeeklyToolUsageChart orgId="org-1" userId="user-1" memberPeriod="30d" totalEvents={123857} />);

    expect(screen.getByText("Usage by tool")).toBeInTheDocument();
    expect(screen.getByText("123,857 Events · Last 30 days")).toBeInTheDocument();
    expect(screen.queryByText("Weekly Usage")).not.toBeInTheDocument();
    expect(screen.queryByRole("combobox")).not.toBeInTheDocument();
  });

  it("follows the page period instead of a month of its own", () => {
    const { rerender } = render(<WeeklyToolUsageChart orgId="org-1" userId="user-1" memberPeriod="7d" projectId="p-1" />);
    expect(mockUseMemberDailyByTool).toHaveBeenLastCalledWith(
      "org-1",
      "user-1",
      { days: 7, period: "day", projectId: "p-1", enabled: true }
    );

    rerender(<WeeklyToolUsageChart orgId="org-1" userId="user-1" memberPeriod="all_time" />);
    expect(mockUseMemberDailyByTool).toHaveBeenLastCalledWith(
      "org-1",
      "user-1",
      expect.objectContaining({ allTime: true, period: "month" })
    );
    expect(screen.getByText("All time")).toBeInTheDocument();
  });

  it("switches to the per-member model series with the Tool | Model toggle", async () => {
    const user = userEvent.setup();
    render(<WeeklyToolUsageChart orgId="org-1" userId="user-1" memberPeriod="30d" />);

    expect(mockUseMemberDailyByModel).toHaveBeenLastCalledWith(
      "org-1",
      "user-1",
      expect.objectContaining({ enabled: false })
    );

    await user.click(screen.getByRole("radio", { name: "Model" }));

    expect(screen.getByText("Usage by model")).toBeInTheDocument();
    expect(mockUseMemberDailyByModel).toHaveBeenLastCalledWith(
      "org-1",
      "user-1",
      expect.objectContaining({ days: 30, period: "week", enabled: true })
    );
    expect(screen.getAllByRole("listitem").map((li) => li.textContent)).toEqual(["gpt-5", "Other"]);
    expect(mockUseDailyByModel).toHaveBeenLastCalledWith("org-1", expect.objectContaining({ enabled: false }));
  });
});
