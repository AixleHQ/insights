import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@/test/utils";
import { BilledVsUsageTrend } from "./BilledVsUsageTrend";
import { formatCost } from "@/lib/formatters";
import type { BillingTrendPoint } from "@/lib/types";

// Render each Line as a probe so lane visibility and styling props are observable in jsdom.
vi.mock("recharts", async (importOriginal) => {
  const actual = await importOriginal<typeof import("recharts")>();
  return {
    ...actual,
    ResponsiveContainer: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
    LineChart: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
    CartesianGrid: () => null,
    XAxis: (props: { tick?: { fill?: string }; axisLine?: unknown; tickFormatter?: (v: number) => string }) => (
      <div data-testid="x-axis" data-fill={props.tick?.fill} data-axis-line={JSON.stringify(props.axisLine)} />
    ),
    YAxis: (props: { width?: number; tick?: { fill?: string }; tickFormatter?: (v: number) => string }) => (
      <div
        data-testid="y-axis"
        data-width={props.width}
        data-fill={props.tick?.fill}
        data-formatted={props.tickFormatter?.(1234567)}
      />
    ),
    Line: (props: {
      dataKey: string
      type?: string
      strokeDasharray?: string
      stroke?: string
      strokeWidth?: number
      name?: string
    }) => (
      <div
        data-testid={`lane-${props.dataKey}`}
        data-type={props.type}
        data-dash={props.strokeDasharray ?? ""}
        data-stroke={props.stroke}
        data-width={props.strokeWidth}
        data-name={props.name}
      />
    ),
  };
});

vi.mock("@/components/ui/chart", () => ({
  ChartContainer: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
  ChartTooltip: () => null,
  ChartTooltipContent: () => null,
}));

const data: BillingTrendPoint[] = [
  { date: "2026-08-01", billed_cost_usd: 100, derived_cost_usd: 95, cost_usd: 100, fixed_cost_usd: 30 },
  { date: "2026-08-02", billed_cost_usd: 100, derived_cost_usd: 100, cost_usd: 100, fixed_cost_usd: 30 },
  // A day with only an estimate (no invoice yet) must be excluded from calibration.
  { date: "2026-08-03", billed_cost_usd: 0, derived_cost_usd: 40, cost_usd: 40, fixed_cost_usd: 30 },
];

describe("BilledVsUsageTrend", () => {
  it("computes calibration only over days that carry both an invoice and an estimate", () => {
    render(<BilledVsUsageTrend data={data} />);

    // billed = 200, usage = 195 over the two closed days → drift = -2.5%. The open day
    // (Aug 3) is excluded, otherwise usage would be 235.
    expect(screen.getByText(/-2\.5%/)).toBeInTheDocument();
    expect(screen.getByText(/\$195\.00 vs \$200\.00/)).toBeInTheDocument();
  });

  it("styles lanes per the money rules: billed solid, AI usage dashed, seats stepped", () => {
    render(<BilledVsUsageTrend data={data} />);
    expect(screen.getByTestId("lane-billed")).toHaveAttribute("data-dash", "");
    expect(screen.getByTestId("lane-usage")).toHaveAttribute("data-dash", "5 4");
    expect(screen.getByTestId("lane-fixed")).toHaveAttribute("data-type", "stepAfter");
  });

  it("shows period totals in the legend that equal the series sums", () => {
    render(<BilledVsUsageTrend data={data} />);
    const legend = screen.getAllByRole("listitem").map((li) => li.textContent);
    expect(legend).toEqual(["Billed$200.00", "AI usage$235.00", "Seats$90.00"]);
  });

  it("draws only the selected lane; seats belong to All only", () => {
    const { rerender } = render(<BilledVsUsageTrend data={data} lane="billed" />);
    expect(screen.getByTestId("lane-billed")).toBeInTheDocument();
    expect(screen.queryByTestId("lane-usage")).not.toBeInTheDocument();
    expect(screen.queryByTestId("lane-fixed")).not.toBeInTheDocument();

    rerender(<BilledVsUsageTrend data={data} lane="usage" />);
    expect(screen.queryByTestId("lane-billed")).not.toBeInTheDocument();
    expect(screen.getByTestId("lane-usage")).toBeInTheDocument();
    expect(screen.getAllByRole("listitem")).toHaveLength(1);
  });

  it("renders a loading skeleton and an error state", () => {
    const { rerender } = render(<BilledVsUsageTrend data={[]} isLoading />);
    expect(screen.queryByText(/Calibration/)).not.toBeInTheDocument();

    rerender(<BilledVsUsageTrend data={[]} isError />);
    expect(screen.getByText("Could not load trend")).toBeInTheDocument();
  });

  it("renders both axes with tokens that resolve at runtime and formatted ticks", () => {
    render(<BilledVsUsageTrend data={data} />);
    const x = screen.getByTestId("x-axis");
    const y = screen.getByTestId("y-axis");
    expect(x).toHaveAttribute("data-fill", "var(--chart-axis)");
    expect(y).toHaveAttribute("data-fill", "var(--chart-axis)");
    expect(x.getAttribute("data-axis-line")).toContain("var(--chart-grid)");
    expect(y).toHaveAttribute("data-formatted", formatCost(1234567));
    for (const lane of ["billed", "usage", "fixed"]) {
      expect(screen.getByTestId(`lane-${lane}`).getAttribute("data-stroke")).not.toContain("--color-chart-");
    }
  });

  it("draws the Seats line as a thick violet stepped line named Seats", () => {
    render(<BilledVsUsageTrend data={data} />);
    const seats = screen.getByTestId("lane-fixed");
    expect(seats).toHaveAttribute("data-type", "stepAfter");
    expect(seats).toHaveAttribute("data-stroke", "var(--chart-money-seats)");
    expect(seats).toHaveAttribute("data-name", "Seats");
    expect(Number(seats.getAttribute("data-width"))).toBeGreaterThanOrEqual(2);
  });

  it("omits Seats but keeps axes when no day has a seat cost", () => {
    const noSeats = data.map((p) => ({ ...p, fixed_cost_usd: 0 }));
    render(<BilledVsUsageTrend data={noSeats} />);
    expect(screen.queryByTestId("lane-fixed")).not.toBeInTheDocument();
    expect(screen.queryByText("Seats")).not.toBeInTheDocument();
    expect(screen.getByTestId("x-axis")).toBeInTheDocument();
    expect(screen.getByTestId("y-axis")).toBeInTheDocument();
  });

  it("renders axes for empty and single-point data without crashing", () => {
    const { rerender } = render(<BilledVsUsageTrend data={[]} />);
    expect(screen.getByTestId("x-axis")).toBeInTheDocument();
    rerender(<BilledVsUsageTrend data={[data[0]]} />);
    expect(screen.getByTestId("y-axis")).toBeInTheDocument();
  });

  it("widens the Y axis so large amounts are not clipped", () => {
    const big = data.map((p) => ({ ...p, billed_cost_usd: 1_200_000, cost_usd: 1_200_000 }));
    render(<BilledVsUsageTrend data={big} />);
    const width = Number(screen.getByTestId("y-axis").getAttribute("data-width"));
    // 11 px tick labels are roughly 7 px per character.
    expect(width).toBeGreaterThanOrEqual(formatCost(1_200_000).length * 7);
  });
});
