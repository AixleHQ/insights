import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { TopToolsChart } from "./TopToolsChart";

describe("TopToolsChart", () => {
  it("renders the Top Tools heading and ranks tools by event count", () => {
    render(
      <TopToolsChart
        data={[
          { tool_name: "cursor", event_count: 60, total_cost: 0.42 },
          { tool_name: "claude_code", event_count: 750, total_cost: 276.33 },
        ]}
        periodDesc="August 2026"
      />
    );

    expect(screen.getByText("Top Tools")).toBeInTheDocument();
    expect(screen.getByText("Most used tools — August 2026")).toBeInTheDocument();
  });

  it("shows an empty state when there is no tool data", () => {
    render(<TopToolsChart data={[]} />);
    expect(screen.getByText("No tool data available")).toBeInTheDocument();
  });

  it("falls back to the legacy copy when no projects list is supplied", () => {
    render(<TopToolsChart data={[]} />);
    expect(screen.getByText("Most used tools by event count")).toBeInTheDocument();
  });

  it("does not show org-wide scope label when no project is selected", () => {
    render(<TopToolsChart data={[]} projects={[{ id: "p1", name: "Aixle Insights" }]} />);
    expect(screen.queryByText("Top tools across your organization")).not.toBeInTheDocument();
  });

  it("shows the selected project's name combined with the period", () => {
    render(
      <TopToolsChart
        data={[]}
        projectId="p1"
        projects={[{ id: "p1", name: "Aixle Insights" }]}
        periodDesc="July 2026"
      />
    );
    expect(screen.getByText("Top tools for Aixle Insights · July 2026")).toBeInTheDocument();
  });
});
