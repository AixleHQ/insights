import { describe, it, expect } from "vitest";
import { render, screen, within } from "@/test/utils";
import type { BillingSummary } from "@/lib/types";
import { TokenEconomicsCard } from "./TokenEconomicsCard";

const summary = {
  blended_cost_per_mtok: 15.18,
  cache_hit_rate: 0.902,
  premium_pct: 43.7,
  by_token_type: {
    input_uncached: 2_000_000,
    cache_read: 4_000_000,
    cache_write_5m: 1_000_000,
    cache_write_1h: 1_000_000,
    output: 2_000_000,
    other: 0,
  },
} as unknown as BillingSummary;

describe("TokenEconomicsCard (Figma Team frame)", () => {
  it("shows the blended rate in the caption and three KPI tiles", () => {
    render(<TokenEconomicsCard summary={summary} />);
    expect(screen.getByText(/Blended rate \$15\.18\/Mtok/)).toBeInTheDocument();
    expect(screen.getByText("90.2%")).toBeInTheDocument();
    expect(screen.getByText("43.7%")).toBeInTheDocument();
  });

  it("folds both cache-write TTLs into one bar and hides an empty Other", () => {
    render(<TokenEconomicsCard summary={summary} />);
    const items = screen.getAllByRole("listitem");
    expect(items.map((li) => li.firstElementChild?.firstElementChild?.textContent)).toEqual([
      "Input (uncached)",
      "Cache read",
      "Cache write",
      "Output",
    ]);
    expect(within(items[2]).getByText("2.0M · 20.0%")).toBeInTheDocument();
  });

  it("keeps Other when it carries tokens", () => {
    const withOther = {
      ...summary,
      by_token_type: { ...summary.by_token_type!, other: 500 },
    } as BillingSummary;
    render(<TokenEconomicsCard summary={withOther} />);
    expect(screen.getByText("Other")).toBeInTheDocument();
  });

  it("shows — for nil ratios and explains the exclusion when Flow cost is present (FLOW-140)", () => {
    render(
      <TokenEconomicsCard
        summary={
          {
            blended_cost_per_mtok: null,
            cache_hit_rate: null,
            premium_pct: null,
            partner_usage_cost_usd: 6,
            by_token_type: { input_uncached: 0, cache_read: 0, cache_write_5m: 0, cache_write_1h: 0, output: 0, other: 0 },
          } as unknown as BillingSummary
        }
      />,
    );
    expect(screen.getAllByText("—")).toHaveLength(3);
    expect(
      screen.getByText("Rates use events with known token counts only. Aixle Flow events without token counts are excluded."),
    ).toBeInTheDocument();
  });

  it("has no exclusion note without Flow cost", () => {
    render(<TokenEconomicsCard summary={{ by_token_type: {} } as unknown as BillingSummary} />);
    expect(screen.queryByText(/Aixle Flow events without token counts/)).not.toBeInTheDocument();
  });
});
