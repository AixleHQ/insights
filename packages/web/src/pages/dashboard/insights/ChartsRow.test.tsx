import { describe, it, expect, vi, beforeEach } from "vitest";
import { Children, isValidElement, type ReactNode } from "react";
import userEvent from "@testing-library/user-event";
import { render, screen } from "@/test/utils";
import type { BillingModelSlice, BillingTrendPoint, TokensByProviderResponse } from "@/lib/types";
import { formatCost } from "@/lib/formatters";
import { getToolColor } from "@/lib/utils";
import { CostTrendMini, UsageByToolMini } from "./ChartsRow";

// Recharts draws nothing in jsdom (no layout), so the props handed to the chart parts are the
// observable contract: which data, which series (Bar keys), which axes and tick format.
const captured = vi.hoisted(() => ({
  data: [] as Record<string, unknown>[],
  bars: [] as { dataKey: string; fill?: string }[],
  xAxis: null as null | { dataKey?: string },
  yAxis: null as null | { tickFormatter?: (v: number) => string },
}));

vi.mock("recharts", async (importOriginal) => {
  const actual = await importOriginal<typeof import("recharts")>();
  return {
    ...actual,
    ResponsiveContainer: ({ children }: { children: ReactNode }) => <div>{children}</div>,
    BarChart: ({ data, children }: { data: Record<string, unknown>[]; children: ReactNode }) => {
      captured.data = data;
      return <div data-testid="bar-chart">{children}</div>;
    },
    Bar: (props: { dataKey: string; fill?: string; children?: ReactNode }) => {
      captured.bars.push(props);
      return <div>{props.children}</div>;
    },
    Cell: () => <div data-testid="bar-cell" />,
    LineChart: ({ children }: { children: ReactNode }) => (
      <div>
        {Children.toArray(children).filter(
          (child) =>
            isValidElement(child) &&
            typeof child.type === "function" &&
            ["XAxis", "YAxis", "Line"].includes(child.type.name),
        )}
      </div>
    ),
    XAxis: (props: {
      dataKey?: string;
      tick?: { fill?: string };
      axisLine?: unknown;
      padding?: { left?: number; right?: number };
    }) => {
      captured.xAxis = props;
      return (
        <div
          data-testid="x-axis"
          data-fill={props.tick?.fill}
          data-axis-line={JSON.stringify(props.axisLine)}
          data-padding={JSON.stringify(props.padding)}
        />
      );
    },
    YAxis: (props: { width?: number; tick?: { fill?: string }; tickFormatter?: (v: number) => string }) => {
      captured.yAxis = props;
      return (
        <div
          data-testid="y-axis"
          data-fill={props.tick?.fill}
          data-width={props.width}
          data-formatted={props.tickFormatter?.(8000)}
        />
      );
    },
    Line: (props: { dataKey: string; type?: string; stroke?: string; strokeWidth?: number; name?: string }) => (
      <div
        data-testid={`line-${props.dataKey}`}
        data-type={props.type}
        data-stroke={props.stroke}
        data-width={props.strokeWidth}
        data-name={props.name}
      />
    ),
  };
});

const model = (name: string, cost: number): BillingModelSlice => ({
  model: name,
  cost_usd: cost,
  billed_cost_usd: cost,
  usage_cost_usd: cost,
  tokens_in: 1000,
  tokens_out: 500,
});

const tokens = (data: TokensByProviderResponse["data"], totals: Record<string, number>): TokensByProviderResponse => ({
  data,
  totals,
  providers: Object.keys(totals),
});

const mini = (t: TokensByProviderResponse | undefined, extra: Partial<React.ComponentProps<typeof UsageByToolMini>> = {}) =>
  render(<UsageByToolMini tokens={t} models={[]} onExpand={() => {}} {...extra} />);

describe("UsageByToolMini (Provider view)", () => {
  beforeEach(() => {
    captured.data = [];
    captured.bars = [];
    captured.xAxis = null;
    captured.yAxis = null;
  });

  it("draws grouped bars per month with a labelled X axis and a compact token Y axis", () => {
    mini(
      tokens(
        [
          { month: "2026-09", providers: { cursor: 800, claude_code: 4_500_000 } },
          { month: "2026-10", providers: { cursor: 800 } },
        ],
        { claude_code: 4_500_000, cursor: 1600 },
      ),
    );

    expect(captured.data.map((d) => d.monthLabel)).toEqual(["Sep", "Oct"]);
    expect(captured.xAxis?.dataKey).toBe("monthLabel");
    expect(captured.yAxis?.tickFormatter?.(4_500_000)).toBe("4.5M");
    expect(captured.bars.map((b) => b.dataKey)).toEqual(["claude_code", "cursor"]);
    expect(captured.bars[1].fill).toBe(getToolColor("cursor"));
    expect(screen.getByText("Usage by provider")).toBeInTheDocument();
    expect(screen.getByText("Tokens per provider")).toBeInTheDocument();
  });

  it("legend lists providers with period token totals in the API order", () => {
    mini(
      tokens([{ month: "2026-10", providers: { claude_code: 4_500_000, cursor: 1600 } }], {
        claude_code: 4_500_000,
        cursor: 1600,
      }),
    );
    expect(screen.getByText("4.5M")).toBeInTheDocument();
    expect(screen.getByText("1.6K")).toBeInTheDocument();
  });

  it("keeps a month with no events as a slot with no values", () => {
    mini(
      tokens(
        [
          { month: "2026-09", providers: {} },
          { month: "2026-10", providers: { cursor: 5 } },
        ],
        { cursor: 5 },
      ),
    );
    expect(captured.data).toHaveLength(2);
    expect(captured.data[0]).toEqual({ monthLabel: "Sep" });
  });

  it("adds the year to month labels when the range spans years", () => {
    mini(
      tokens(
        [
          { month: "2025-12", providers: { cursor: 1 } },
          { month: "2026-01", providers: { cursor: 1 } },
        ],
        { cursor: 2 },
      ),
    );
    expect(captured.data.map((d) => d.monthLabel)).toEqual(["Dec 25", "Jan 26"]);
  });

  it("uses the unmapped colour for unknown providers without crashing", () => {
    mini(tokens([{ month: "2026-10", providers: { windsurf: 10 } }], { windsurf: 10 }));
    expect(captured.bars[0].fill).toBe(getToolColor("windsurf"));
    expect(screen.getByText(/Windsurf/)).toBeInTheDocument();
  });

  it("toggle reads Provider / Model and no longer Tool", () => {
    mini(tokens([{ month: "2026-10", providers: { cursor: 10 } }], { cursor: 10 }));
    expect(screen.getByRole("tab", { name: "Provider" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Model" })).toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: "Tool" })).not.toBeInTheDocument();
  });

  it("draws one group for a single month", () => {
    mini(tokens([{ month: "2026-10", providers: { cursor: 10 } }], { cursor: 10 }));
    expect(captured.data).toHaveLength(1);
  });

  it("draws flat bars and a '0' legend value when every total is zero", () => {
    mini(tokens([{ month: "2026-10", providers: { cursor: 0 } }], { cursor: 0 }));
    expect(captured.bars).toHaveLength(1);
    expect(screen.getByText("0")).toBeInTheDocument();
    expect(screen.queryByText("No usage data")).not.toBeInTheDocument();
  });

  it("shows 'No usage data' and no chart when there are no months", () => {
    mini(tokens([], {}));
    expect(screen.getAllByText("No usage data").length).toBeGreaterThanOrEqual(1);
    expect(screen.queryByTestId("bar-chart")).not.toBeInTheDocument();
  });

  it("shows a skeleton while loading", () => {
    mini(undefined, { isLoading: true });
    expect(screen.queryByTestId("bar-chart")).not.toBeInTheDocument();
    expect(screen.queryByText("No usage data")).not.toBeInTheDocument();
  });

  it("shows the error state with Retry instead of the empty state", async () => {
    const onRetry = vi.fn();
    const user = userEvent.setup();
    mini(undefined, { isError: true, onRetry });
    expect(screen.queryByText("No usage data")).not.toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Try again" }));
    expect(onRetry).toHaveBeenCalledTimes(1);
  });

  it("Model view keeps billing dollars, sorted by spend", async () => {
    const user = userEvent.setup();
    render(
      <UsageByToolMini
        tokens={undefined}
        models={[
          { model: "a", cost_usd: 10, tokens_in: 1, tokens_out: 1 },
          { model: "b", cost_usd: 100, tokens_in: 1, tokens_out: 1 },
        ] as never}
        onExpand={() => {}}
      />,
    );
    await user.click(screen.getByRole("tab", { name: "Model" }));
    expect(screen.getAllByText(/^\$\d/).map((el) => el.textContent)).toEqual(["$100.00", "$10.00"]);
    expect(captured.data.map((d) => d.value)).toEqual([100, 10]);
  });
});

describe("UsageByToolMini model mode", () => {
  it("shows display names in the legend and keeps unique keys for IDs sharing a label", async () => {
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    render(
      <UsageByToolMini
        tokens={undefined}
        isLoading={false}
        onExpand={() => {}}
        models={[
          model("claude-sonnet-4-5", 3),
          model("claude-sonnet-4-5-20250929", 2),
          model("anthropic/claude-sonnet-5", 1),
        ]}
      />
    );
    await userEvent.click(screen.getByRole("tab", { name: "Model" }));

    expect(screen.getAllByText("Claude Sonnet 4.5")).toHaveLength(2);
    expect(screen.getByText("Claude Sonnet 5")).toBeInTheDocument();
    expect(screen.queryByText("anthropic/claude-sonnet-5")).not.toBeInTheDocument();
    expect(screen.getAllByTestId("bar-cell")).toHaveLength(3);
    const keyWarnings = errorSpy.mock.calls.filter((c) => String(c[0]).includes("same key"));
    expect(keyWarnings).toHaveLength(0);
    errorSpy.mockRestore();
  });
});

const point = (date: string, fixed: number | null): BillingTrendPoint => ({
  date,
  billed_cost_usd: 100,
  derived_cost_usd: 90,
  cost_usd: 100,
  fixed_cost_usd: fixed ?? undefined,
});

describe("CostTrendMini", () => {
  it("renders date and amount axes with runtime chart tokens", () => {
    render(<CostTrendMini data={[point("2026-08-01", 30), point("2026-08-02", 30)]} onExpand={() => {}} />);

    const x = screen.getByTestId("x-axis");
    const y = screen.getByTestId("y-axis");
    expect(x).toHaveAttribute("data-fill", "var(--chart-axis)");
    expect(y).toHaveAttribute("data-fill", "var(--chart-axis)");
    expect(x.getAttribute("data-axis-line")).toContain("var(--chart-grid)");
    expect(JSON.parse(x.getAttribute("data-padding") ?? "null")).toEqual({ left: 24, right: 24 });
    expect(y).toHaveAttribute("data-formatted", formatCost(8000));
    expect(Number(y.getAttribute("data-width"))).toBeGreaterThanOrEqual(formatCost(8000).length * 7);
    for (const line of ["seats", "billed", "usage"]) {
      expect(screen.getByTestId(`line-${line}`).getAttribute("data-stroke")).not.toContain("--color-chart-");
    }
  });

  it("draws Seats as a thick violet stepped line", () => {
    render(<CostTrendMini data={[point("2026-08-01", 30), point("2026-08-02", 30)]} onExpand={() => {}} />);
    const seats = screen.getByTestId("line-seats");
    expect(seats).toHaveAttribute("data-type", "stepAfter");
    expect(seats).toHaveAttribute("data-stroke", "var(--chart-money-seats)");
    expect(seats).toHaveAttribute("data-name", "Seats");
    expect(Number(seats.getAttribute("data-width"))).toBeGreaterThanOrEqual(2.5);
  });

  it("widens the Y axis so large amounts are not clipped", () => {
    const big = { ...point("2026-08-01", 30), billed_cost_usd: 1_200_000 };
    render(<CostTrendMini data={[big, point("2026-08-02", 30)]} onExpand={() => {}} />);
    const width = Number(screen.getByTestId("y-axis").getAttribute("data-width"));
    expect(width).toBeGreaterThanOrEqual(formatCost(1_200_000).length * 7);
  });

  it("omits Seats but keeps axes when there is no seat cost", () => {
    render(<CostTrendMini data={[point("2026-08-01", null), point("2026-08-02", 0)]} onExpand={() => {}} />);
    expect(screen.queryByTestId("line-seats")).not.toBeInTheDocument();
    expect(screen.queryByText(/Seats/)).not.toBeInTheDocument();
    expect(screen.getByTestId("x-axis")).toBeInTheDocument();
    expect(screen.getByTestId("y-axis")).toBeInTheDocument();
  });

  it("renders axes for empty and single-point data without crashing", () => {
    const { unmount } = render(<CostTrendMini data={[]} onExpand={() => {}} />);
    expect(screen.getByTestId("y-axis")).toBeInTheDocument();
    unmount();
    render(<CostTrendMini data={[point("2026-08-01", 30)]} onExpand={() => {}} />);
    expect(screen.getByTestId("x-axis")).toBeInTheDocument();
  });
});
