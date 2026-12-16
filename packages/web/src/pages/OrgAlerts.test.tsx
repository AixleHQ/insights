import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { OrgAlerts } from "./OrgAlerts";

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1", name: "Acme" } }),
}));

const mockAlerts = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useAlerts: () => mockAlerts(),
}));

vi.mock("@/lib/config", () => ({
  config: { appEnv: "staging" },
}));

function renderAlerts(path = "/alerts") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <OrgAlerts />
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mockAlerts.mockReturnValue({ data: [], isLoading: false });
});

describe("OrgAlerts demo query param", () => {
  it("shows the empty state when the API has no alerts", () => {
    renderAlerts();
    expect(screen.getByText("No alerts fired yet")).toBeInTheDocument();
    expect(screen.queryByText("Cost threshold exceeded")).not.toBeInTheDocument();
  });

  it("seeds demo rows when demoAlerts=1 is in the URL", () => {
    renderAlerts("/alerts?demoAlerts=1");
    expect(screen.getByText("Cost threshold exceeded")).toBeInTheDocument();
    expect(screen.getByText("Usage spike detected")).toBeInTheDocument();
    expect(screen.queryByText("No alerts fired yet")).not.toBeInTheDocument();
  });
});
