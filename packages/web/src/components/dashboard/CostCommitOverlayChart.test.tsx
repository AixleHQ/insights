import { cloneElement, type ReactElement } from "react";
import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@/test/utils";
import { CostCommitOverlayChart, CostCommitTooltip } from "./CostCommitOverlayChart";
import type { CostCommitPoint } from "@/lib/types";

// Give the real chart a fixed size so Recharts lays out in jsdom. Only the container is replaced.
vi.mock("recharts", async (importOriginal) => {
  const actual = await importOriginal<typeof import("recharts")>();
  return {
    ...actual,
    ResponsiveContainer: ({ children }: { children: ReactElement }) =>
      cloneElement(children, { width: 600, height: 300 } as object),
  };
});

function sampleData(): CostCommitPoint[] {
  return [
    { date: "2026-06-01", cost_usd: 5, commit_count: 2, cost_index: 50, commit_index: 40 },
    { date: "2026-06-02", cost_usd: 10, commit_count: 5, cost_index: 100, commit_index: 100 },
    { date: "2026-06-03", cost_usd: 0, commit_count: 0, cost_index: 0, commit_index: 0 },
  ];
}

describe("CostCommitOverlayChart", () => {
  it("renders the title and the dual-axis caption", () => {
    render(<CostCommitOverlayChart data={sampleData()} />);

    expect(screen.getByText("Cost x Commits")).toBeInTheDocument();
    expect(screen.getByText(/left axis/i)).toBeInTheDocument();
    // Caption is explicit that the two axes scale independently from zero (no 0–100 index).
    expect(screen.getByText(/each axis scales\s+independently from zero/i)).toBeInTheDocument();
  });

  it("retitles for the selected metric and hides its header on full-screen pages", () => {
    const { rerender } = render(<CostCommitOverlayChart data={sampleData()} metric="prs" />);
    expect(screen.getByText("Cost x PRs")).toBeInTheDocument();
    expect(screen.getByText(/PR count \(right axis\)/)).toBeInTheDocument();

    rerender(<CostCommitOverlayChart data={sampleData()} hideHeader />);
    expect(screen.queryByText("Cost x Commits")).not.toBeInTheDocument();
  });

  it("legends cost and the selected metric (never colour alone)", () => {
    render(<CostCommitOverlayChart data={sampleData()} metric="lines" />);
    const items = screen.getAllByRole("listitem").map((li) => li.textContent);
    expect(items).toEqual(["Cost", "Lines"]);
  });

  it("renders sub-$0.001 cost ticks without truncation", () => {
    const { container } = render(
      <CostCommitOverlayChart
        data={[
          { date: "2026-06-01", cost_usd: 0.000004, commit_count: 1, cost_index: 100, commit_index: 100 },
          { date: "2026-06-02", cost_usd: 0.000002, commit_count: 2, cost_index: 50, commit_index: 100 },
        ]}
      />,
    );
    const ticks = Array.from(container.querySelectorAll(".recharts-yAxis .recharts-cartesian-axis-tick-value")).map(
      (n) => n.textContent,
    );
    expect(ticks).toContain("$0.000004");
    expect(container.textContent).not.toContain("…");
    const axisWidth = Number(container.querySelector(".recharts-yAxis .recharts-cartesian-axis-tick-value")!.getAttribute("width"));
    expect(axisWidth).toBeGreaterThan(64);
  });

  it("shows an empty state when there is no data", () => {
    render(<CostCommitOverlayChart data={[]} />);
    expect(screen.getByText(/no activity for this period/i)).toBeInTheDocument();
  });

  it("shows a skeleton while loading", () => {
    const { container } = render(<CostCommitOverlayChart data={[]} isLoading />);
    expect(screen.queryByText(/no activity/i)).not.toBeInTheDocument();
    expect(container.querySelector(".animate-pulse")).toBeTruthy();
  });

  it("shows an error state with retry", () => {
    const onRetry = vi.fn();
    render(<CostCommitOverlayChart data={[]} isError onRetry={onRetry} />);
    expect(screen.getByText(/could not load chart/i)).toBeInTheDocument();
  });
});

describe("CostCommitTooltip", () => {
  const point: CostCommitPoint = {
    date: "2026-06-02",
    cost_usd: 12.5,
    commit_count: 5,
    cost_index: 100,
    commit_index: 100,
  };

  it("renders the RAW dollar cost and RAW commit count, never the index", () => {
    render(<CostCommitTooltip active payload={[{ payload: point }]} />);

    expect(screen.getByText("Cost: $12.50")).toBeInTheDocument();
    expect(screen.getByText("Commits: 5")).toBeInTheDocument();
    // The 0–100 index must never leak into the tooltip text.
    expect(screen.queryByText(/100/)).not.toBeInTheDocument();
  });

  it("renders micro-costs via formatCost (4 dp), not a truncated index", () => {
    render(
      <CostCommitTooltip
        active
        payload={[{ payload: { ...point, cost_usd: 0.0012, cost_index: 3 } }]}
      />,
    );
    expect(screen.getByText("Cost: $0.0012")).toBeInTheDocument();
  });

  it("shows the selected metric count", () => {
    render(<CostCommitTooltip active metric="prs" payload={[{ payload: { ...point, pr_count: 7 } }]} />);
    expect(screen.getByText("PRs: 7")).toBeInTheDocument();
  });

  it("renders nothing when inactive or empty", () => {
    const { container: inactive } = render(<CostCommitTooltip active={false} payload={[{ payload: point }]} />);
    expect(inactive).toBeEmptyDOMElement();

    const { container: empty } = render(<CostCommitTooltip active payload={[]} />);
    expect(empty).toBeEmptyDOMElement();
  });
});
