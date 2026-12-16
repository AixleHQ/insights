import { describe, expect, it } from "vitest";
import { render, screen } from "@/test/utils";
import type { BillingModelSlice } from "@/lib/types";
import { UsageByToolCard } from "./UsageByToolCard";

const model = (name: string, cost: number): BillingModelSlice => ({
  model: name,
  cost_usd: cost,
  billed_cost_usd: cost,
  usage_cost_usd: cost,
  tokens_in: 1000,
  tokens_out: 500,
});

describe("UsageByToolCard groupBy=model", () => {
  it("shows display names and keeps the raw ID only in title", () => {
    render(
      <UsageByToolCard
        tools={[]}
        providers={[]}
        groupBy="model"
        showChart={false}
        models={[
          model("anthropic/claude-sonnet-5", 5),
          model("claude-sonnet-4-5", 4),
          model("claude-sonnet-4-5-20250929", 3),
          model("some-model", 2),
          model("unknown", 1),
        ]}
      />
    );
    expect(screen.getByText("Claude Sonnet 5")).toHaveAttribute("title", "anthropic/claude-sonnet-5");
    // two raw IDs with one label stay two rows
    expect(screen.getAllByText("Claude Sonnet 4.5")).toHaveLength(2);
    expect(screen.getByText("some-model")).toBeInTheDocument();
    expect(screen.getByText("Unknown model")).toBeInTheDocument();
    expect(screen.queryByText("anthropic/claude-sonnet-5")).not.toBeInTheDocument();
  });
});
