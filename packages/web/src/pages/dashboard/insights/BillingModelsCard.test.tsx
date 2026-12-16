import { render, screen, within } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import type { BillingProviderSlice, BillingSummary } from "@/lib/types";
import { BillingModelsCard } from "./BillingModelsCard";
import { formatCost } from "@/lib/formatters";

const summary = {
  total_cost_usd: 612.3,
  billed_cost_usd: 612.3,
  derived_cost_usd: 41.2,
  by_billing_model: { usage: 340.1, seat: 272.2 },
  usage_cost_usd: 284.1,
  at_api_rates_usd: 367.47,
  billing_model_ledger: {
    metered: { invoiced_usd: 340.1, accrued_usd: 25.2 },
    fixed: { invoiced_usd: 272.2, accrued_usd: 16 },
  },
} as BillingSummary;

const providers = [
  { provider: "anthropic_api", cost_usd: 300, line_item_count: 3, billing_models: ["usage"] },
  { provider: "openrouter_api", cost_usd: 40, line_item_count: 1, billing_models: ["usage"] },
  { provider: "cursor", cost_usd: 272.2, line_item_count: 1, billing_models: ["seat"] },
] as BillingProviderSlice[];

function row(name: string) {
  return within(screen.getByText(name).closest("tr") as HTMLElement);
}

describe("BillingModelsCard", () => {
  it("renders the billing models as a table with the Figma columns", () => {
    render(<BillingModelsCard summary={summary} providers={providers} />);
    for (const col of ["Billing model", "Plans", "Invoiced", "Accrued", "AI usage", "Difference"]) {
      expect(screen.getByRole("columnheader", { name: col })).toBeInTheDocument();
    }
    expect(screen.getAllByRole("row")).toHaveLength(4);
  });

  it("fills the metered row from the ledger, usage estimate and provider plans", () => {
    render(<BillingModelsCard summary={summary} providers={providers} />);
    const metered = row("Metered");
    expect(metered.getByText("Anthropic API · OpenRouter API")).toBeInTheDocument();
    expect(metered.getByText(formatCost(340.1))).toBeInTheDocument();
    expect(metered.getByText(formatCost(25.2))).toBeInTheDocument();
    expect(metered.getByText(formatCost(284.1))).toBeInTheDocument();
    expect(metered.getByText("-16.5%")).toBeInTheDocument();
  });

  it("shows seats without AI usage or difference, and the API-rate estimate row", () => {
    render(<BillingModelsCard summary={summary} providers={providers} />);
    const seats = row("Seats");
    expect(seats.getByText("Cursor")).toBeInTheDocument();
    expect(seats.getByText(formatCost(272.2))).toBeInTheDocument();
    expect(seats.getAllByText("—")).toHaveLength(2);

    const estimate = row("AI usage estimate");
    expect(estimate.getByText("Seat & pool tokens repriced at API rates")).toBeInTheDocument();
    expect(estimate.getByText(formatCost(367.47))).toBeInTheDocument();
  });

  it("dashes the difference while accrued spend exceeds the invoice", () => {
    render(
      <BillingModelsCard
        summary={{
          ...summary,
          usage_cost_usd: 25.7,
          billing_model_ledger: {
            metered: { invoiced_usd: 0.0093, accrued_usd: 25.7 },
            fixed: { invoiced_usd: 0, accrued_usd: 0 },
          },
        }}
        providers={providers}
      />
    );
    const metered = row("Metered");
    expect(metered.getByText(formatCost(0.0093))).toBeInTheDocument();
    expect(metered.queryByText(/%$/)).not.toBeInTheDocument();
    expect(metered.getByText("—")).toBeInTheDocument();
  });

  it("dashes the difference when nothing was invoiced", () => {
    render(
      <BillingModelsCard
        summary={{
          ...summary,
          billing_model_ledger: {
            metered: { invoiced_usd: 0, accrued_usd: 0.0316 },
            fixed: { invoiced_usd: 0, accrued_usd: 0 },
          },
        }}
      />
    );
    const metered = row("Metered");
    expect(metered.getAllByText("—").length).toBeGreaterThanOrEqual(2); // plans + difference
  });

  it("shows an Aixle Flow estimate lane and note only when Flow cost is above 0 (FLOW-140)", () => {
    const { rerender } = render(<BillingModelsCard summary={{ ...summary, partner_usage_cost_usd: 6 }} />);
    expect(screen.getByText("Aixle Flow")).toBeInTheDocument();
    expect(screen.getByText(formatCost(6))).toBeInTheDocument();
    expect(screen.getByText("Aixle Flow is an estimate and is not part of the invoice.")).toBeInTheDocument();

    rerender(<BillingModelsCard summary={{ ...summary, partner_usage_cost_usd: 0 }} />);
    expect(screen.queryByText("Aixle Flow")).not.toBeInTheDocument();
  });
});
