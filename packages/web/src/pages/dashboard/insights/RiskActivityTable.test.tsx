import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import userEvent from "@testing-library/user-event";
import type { RiskAlertRow } from "@/hooks/useApi";
import { RiskActivityTable } from "./RiskActivityTable";

const navigate = vi.fn();
vi.mock("react-router-dom", async (importOriginal) => ({
  ...(await importOriginal<typeof import("react-router-dom")>()),
  useNavigate: () => navigate,
}));

const row = (overrides: Partial<RiskAlertRow>): RiskAlertRow => ({
  toolName: "claude_code",
  source: "native",
  eventCount: 0,
  alertCount: 0,
  totalEvents: 10,
  scanned: 0,
  tokensIn: 0,
  tokensOut: 0,
  costUsd: 0,
  promptContent: "none",
  ...overrides,
});

const renderTable = (rows: RiskAlertRow[]) =>
  render(
    <MemoryRouter>
      <RiskActivityTable rows={rows} />
    </MemoryRouter>,
  );

describe("RiskActivityTable Aixle Flow rows (FLOW-140)", () => {
  it("labels a Flow row '<Tool> · Aixle Flow' with a 'not collected' pill, beside the native row", () => {
    renderTable([
      row({ source: "native", promptContent: "captured", scanned: 4, alertCount: 1, eventCount: 1 }),
      row({ source: "aixle_flow", promptContent: "not_collected", totalEvents: 30 }),
    ]);

    expect(screen.getByText("Claude Code")).toBeInTheDocument();
    expect(screen.getByText("Claude Code · Aixle Flow")).toBeInTheDocument();
    expect(screen.getByText("not collected")).toBeInTheDocument();
    expect(screen.getByText("captured")).toBeInTheDocument();
  });

  it("counts Flow events in the coverage denominator (4 scanned of 40 events = 10.0%)", () => {
    renderTable([
      row({ promptContent: "captured", scanned: 4, alertCount: 1, eventCount: 1 }),
      row({ source: "aixle_flow", promptContent: "not_collected", totalEvents: 30 }),
    ]);

    expect(screen.getByText("Detection covers 10.0% of events")).toBeInTheDocument();
  });

  it("shows a zero-alert Flow-only tool with 0 alerts", () => {
    renderTable([row({ toolName: "grok", source: "aixle_flow", promptContent: "not_collected", totalEvents: 3 })]);

    expect(screen.getByText("Grok · Aixle Flow")).toBeInTheDocument();
    expect(screen.getByText("0")).toBeInTheDocument();
  });

  it("only links rows with alerts to the events list", async () => {
    navigate.mockClear();
    renderTable([
      row({ toolName: "cursor", alertCount: 2, eventCount: 2, scanned: 5, promptContent: "captured" }),
      row({ toolName: "grok", source: "aixle_flow", promptContent: "not_collected" }),
    ]);

    await userEvent.click(screen.getByText("Grok · Aixle Flow"));
    expect(navigate).not.toHaveBeenCalled();
    await userEvent.click(screen.getByText("Cursor"));
    expect(navigate).toHaveBeenCalledTimes(1);
  });

  it("reads 'No events in this period' when the table has no rows", () => {
    renderTable([]);

    expect(screen.getByText("No events in this period")).toBeInTheDocument();
    expect(screen.queryByText("No risk events detected")).not.toBeInTheDocument();
  });
});
