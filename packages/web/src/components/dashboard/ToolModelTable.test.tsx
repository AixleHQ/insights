import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { ToolModelTable } from "./ToolModelTable";
import type { ToolModelStat } from "@/lib/types";

const mockModels: ToolModelStat[] = [
  {
    name: "openai/gpt-4o",
    provider: "openai",
    model: "gpt-4o",
    displayName: "openai/gpt-4o",
    eventCount: 200,
    tokensIn: 80000,
    tokensOut: 20000,
    costUsd: 2.4,
    price_per_million_input: 5.0,
    price_per_million_output: 15.0,
  },
  {
    name: "openai/gpt-3.5-turbo",
    provider: "openai",
    model: "gpt-3.5-turbo",
    displayName: "openai/gpt-3.5-turbo",
    eventCount: 500,
    tokensIn: 150000,
    tokensOut: 50000,
    costUsd: 0.3,
    price_per_million_input: 0.5,
    price_per_million_output: 1.5,
  },
  {
    name: "anthropic/claude-3-haiku",
    provider: "anthropic",
    model: "claude-3-haiku",
    displayName: "anthropic/claude-3-haiku",
    eventCount: 100,
    tokensIn: 30000,
    tokensOut: 10000,
    costUsd: 0.08,
    price_per_million_input: null,
    price_per_million_output: null,
  },
];

describe("ToolModelTable", () => {
  it("shows skeleton rows while loading", () => {
    render(<ToolModelTable models={[]} isLoading={true} />);
    expect(screen.getByText("Model")).toBeInTheDocument();
    expect(screen.queryByText("No model data")).not.toBeInTheDocument();
  });

  it("shows empty state when no models", () => {
    render(<ToolModelTable models={[]} isLoading={false} />);
    expect(screen.getByText("No model data for this period.")).toBeInTheDocument();
  });

  it("renders model names", () => {
    render(<ToolModelTable models={mockModels} isLoading={false} />);
    expect(screen.getByText("GPT-4o")).toBeInTheDocument();
    expect(screen.getByText("gpt-3.5-turbo")).toBeInTheDocument();
    expect(screen.getByText("Claude Haiku 3")).toBeInTheDocument();
  });

  it("shows — for null pricing columns", () => {
    render(<ToolModelTable models={mockModels} isLoading={false} />);
    // claude-3-haiku has null pricing — both input and output show —
    const dashes = screen.getAllByText("—");
    expect(dashes.length).toBeGreaterThanOrEqual(2);
  });

  it("shows numeric $/M values when pricing is available", () => {
    render(<ToolModelTable models={mockModels} isLoading={false} />);
    expect(screen.getByText("$5.00")).toBeInTheDocument();
    expect(screen.getByText("$15.00")).toBeInTheDocument();
  });

  it("renders all model rows in the order provided", () => {
    render(<ToolModelTable models={mockModels} isLoading={false} />);
    const rows = screen.getAllByRole("row");
    expect(rows[1]).toHaveTextContent("GPT-4o");
    expect(rows[2]).toHaveTextContent("gpt-3.5-turbo");
    expect(rows[3]).toHaveTextContent("Claude Haiku 3");
  });

  it("renders display names for prefixed, dated and unknown IDs", () => {
    const base = mockModels[0];
    const models: ToolModelStat[] = [
      { ...base, name: "anthropic/claude-sonnet-5", displayName: "anthropic/claude-sonnet-5" },
      { ...base, name: "claude-sonnet-4-5-20250929", displayName: "claude-sonnet-4-5-20250929" },
      { ...base, name: "some-model", displayName: "some-model" },
      { ...base, name: "unknown", displayName: "unknown" },
    ];
    render(<ToolModelTable models={models} isLoading={false} />);
    expect(screen.getByText("Claude Sonnet 5")).toBeInTheDocument();
    expect(screen.getByText("Claude Sonnet 4.5")).toBeInTheDocument();
    expect(screen.getByText("some-model")).toBeInTheDocument();
    expect(screen.getByText("Unknown model")).toBeInTheDocument();
  });
});
