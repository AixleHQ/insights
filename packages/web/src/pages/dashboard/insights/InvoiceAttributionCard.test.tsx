import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it } from "vitest";
import type { BillingSummary } from "@/lib/types";
import { InvoiceAttributionCard } from "./InvoiceAttributionCard";

const HELP =
  "The share of spend that can still be attributed once OTEL is rolled out and API keys are mapped.";

// total 1000, pooled 200, mappable 100, deleted 50 → ceiling 80%, explained 65%, recoverable 15.
function makeSummary(overrides: Partial<BillingSummary> = {}): BillingSummary {
  return {
    total_cost_usd: 1000,
    billed_cost_usd: 1000,
    derived_cost_usd: 0,
    by_billing_model: {},
    unattributed_by_bucket: { __Pooled__: 200, __Untracked__: 100, __Deleted__: 50 },
    no_project_cost_usd: 100,
    org_level_cost_usd: 200,
    ...overrides,
  } as BillingSummary;
}

describe("InvoiceAttributionCard recoverable copy", () => {
  it("shows the recoverable share as a percentage of spend, not points", () => {
    render(<InvoiceAttributionCard summary={makeSummary()} />);
    expect(screen.getByText(/15% of spend recoverable in this view\./)).toBeInTheDocument();
    expect(screen.queryByText(/pts recoverable/)).not.toBeInTheDocument();
  });

  it("shows the sentence on the By project tab", async () => {
    render(<InvoiceAttributionCard summary={makeSummary()} />);
    await userEvent.click(screen.getByText("By project"));
    // project view: ceiling 80%, attributed 70% → 10
    expect(screen.getByText(/10% of spend recoverable in this view\./)).toBeInTheDocument();
  });

  it("explains the figure in help text on focus", async () => {
    render(<InvoiceAttributionCard summary={makeSummary()} />);
    await userEvent.tab();
    const trigger = screen.getByRole("button", { name: "What does recoverable mean?" });
    trigger.focus();
    expect((await screen.findAllByText(HELP)).length).toBeGreaterThan(0);
  });

  it("renders no sentence or help trigger when nothing is recoverable", () => {
    render(
      <InvoiceAttributionCard
        summary={makeSummary({ unattributed_by_bucket: { __Pooled__: 200 } })}
      />,
    );
    expect(screen.queryByText(/recoverable in this view/)).not.toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "What does recoverable mean?" }),
    ).not.toBeInTheDocument();
  });

  it("renders no footer when summary is undefined", () => {
    render(<InvoiceAttributionCard summary={undefined} />);
    expect(screen.queryByText(/recoverable in this view/)).not.toBeInTheDocument();
  });
});

const flowSummary = {
  total_cost_usd: 100,
  billed_cost_usd: 60,
  derived_cost_usd: 40,
  by_billing_model: { usage: 100 },
  unattributed_by_bucket: { __Pooled__: 0, __Untracked__: 30, __Deleted__: 0 },
  untracked_partner_cost_usd: 10,
} as unknown as BillingSummary;

describe("InvoiceAttributionCard Aixle Flow carve-out (FLOW-140)", () => {
  it("splits the Flow share out of Unattributed as 'Untracked · Aixle Flow', keeping the sum", () => {
    render(<InvoiceAttributionCard summary={flowSummary} />);

    expect(screen.getByText("Untracked · Aixle Flow")).toBeInTheDocument();
    expect(screen.getByText(/Aixle Flow usage with no matched person/)).toBeInTheDocument();
    // Unattributed = 30 - 10; Flow = 10; the rest (70) is attributed metered.
    expect(screen.getByText("$20.00")).toBeInTheDocument();
    expect(screen.getByText("$10.00")).toBeInTheDocument();
    expect(screen.getByText("$70.00")).toBeInTheDocument();
  });

  it("hides the Flow segment when its amount is 0", () => {
    render(<InvoiceAttributionCard summary={{ ...flowSummary, untracked_partner_cost_usd: 0 }} />);

    expect(screen.queryByText("Untracked · Aixle Flow")).not.toBeInTheDocument();
    expect(screen.getByText("$30.00")).toBeInTheDocument();
  });
});
