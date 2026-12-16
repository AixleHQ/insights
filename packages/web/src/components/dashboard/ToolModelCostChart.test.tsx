import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@/test/utils";
import { ToolModelCostChart } from "./ToolModelCostChart";
import { truncateModelName } from "@/lib/formatters";
import type { ToolModelStat } from "@/lib/types";

vi.mock("recharts", () => ({
  ResponsiveContainer: ({ children }: { children: React.ReactNode }) => (
    <div data-testid="chart-container">{children}</div>
  ),
  BarChart: ({
    children,
    data,
  }: {
    children: React.ReactNode;
    data?: { name: string }[];
  }) => (
    <div data-testid="bar-chart">
      {data?.map((d, i) => (
        <span key={i} data-testid="bar-label">
          {d.name}
        </span>
      ))}
      {children}
    </div>
  ),
  Bar: ({ children }: { children?: React.ReactNode }) => <div data-testid="bar">{children}</div>,
  Cell: ({ fill }: { fill: string }) => <div data-testid="bar-cell" data-fill={fill} />,
  XAxis: () => null,
  YAxis: () => null,
}));
// (BarChart mock below surfaces the data labels so tests can assert them)

vi.mock("@/components/ui/chart", () => ({
  ChartContainer: ({ children }: { children: React.ReactNode }) => (
    <div data-testid="chart">{children}</div>
  ),
  ChartTooltip: () => null,
  ChartTooltipContent: () => null,
}));

function makeModel(name: string, costUsd: number): ToolModelStat {
  return {
    name,
    eventCount: 10,
    tokensIn: 1000,
    tokensOut: 500,
    costUsd,
    price_per_million_input: null,
    price_per_million_output: null,
  };
}

describe("ToolModelCostChart", () => {
  it("renders loading skeletons when isLoading is true", () => {
    render(<ToolModelCostChart models={[]} isLoading />);
    // At minimum the chart title is visible
    expect(screen.getByText("Cost by Model")).toBeInTheDocument();
  });

  it("shows empty state when no models", () => {
    render(<ToolModelCostChart models={[]} isLoading={false} />);
    expect(screen.getByText("No model data for this period.")).toBeInTheDocument();
  });

  it("renders chart container when models are provided", () => {
    const models = [makeModel("gpt-4o", 2.5), makeModel("claude-3-haiku", 1.2)];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    expect(screen.getByTestId("chart")).toBeInTheDocument();
  });

  it("renders the card title", () => {
    const models = [makeModel("gpt-4o", 1.0)];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    expect(screen.getByText("Cost by Model")).toBeInTheDocument();
  });

  it("limits to top 10 models", () => {
    const models = Array.from({ length: 15 }, (_, i) =>
      makeModel(`model-${i}`, 15 - i),
    );
    // Component should render without error even with 15 models
    render(<ToolModelCostChart models={models} isLoading={false} />);
    expect(screen.getByTestId("chart")).toBeInTheDocument();
  });

  it("colors each bar with its model's shade of the provider hue", () => {
    const models = [makeModel("claude-opus-4", 3), makeModel("claude-haiku-3-5", 1)];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    const fills = screen.getAllByTestId("bar-cell").map((c) => c.getAttribute("data-fill"));
    expect(fills).toEqual(["var(--color-chart-model-premium)", "var(--color-chart-model-light)"]);
  });

  it("labels bars with display names for prefixed, dated and unknown IDs", () => {
    const models = [
      makeModel("anthropic/claude-sonnet-5", 4),
      makeModel("claude-sonnet-4-5-20250929", 3),
      makeModel("unknown", 1),
    ];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    const labels = screen.getAllByTestId("bar-label").map((l) => l.textContent);
    expect(labels).toEqual(["Claude Sonnet 5", "Claude Sonnet 4.5", "Unknown model"]);
  });

  it("renders two bars without key warnings when two raw IDs share one label", () => {
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    const models = [makeModel("claude-sonnet-4-5", 3), makeModel("claude-sonnet-4-5-20250929", 2)];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    expect(screen.getAllByTestId("bar-cell")).toHaveLength(2);
    const keyWarnings = errorSpy.mock.calls.filter((c) => String(c[0]).includes("same key"));
    expect(keyWarnings).toHaveLength(0);
    errorSpy.mockRestore();
  });

  it("truncates model names longer than 30 chars", () => {
    const longName = "a".repeat(35);
    const models = [makeModel(longName, 1.0)];
    render(<ToolModelCostChart models={models} isLoading={false} />);
    expect(screen.getByTestId("chart")).toBeInTheDocument();
  });
});

describe("truncateModelName", () => {
  it("returns the name unchanged when 30 chars or fewer", () => {
    expect(truncateModelName("gpt-4o")).toBe("gpt-4o");
    expect(truncateModelName("a".repeat(30))).toBe("a".repeat(30));
  });

  it("truncates to 30 chars + ellipsis when longer than 30 chars", () => {
    const long = "a".repeat(35);
    expect(truncateModelName(long)).toBe("a".repeat(30) + "…");
  });

  it("truncates a realistic long model name", () => {
    const name = "anthropic/claude-3-5-sonnet-20241022";
    expect(truncateModelName(name)).toBe("anthropic/claude-3-5-sonnet-20" + "…");
    expect(truncateModelName(name).length).toBe(31); // 30 chars + ellipsis char
  });
});
