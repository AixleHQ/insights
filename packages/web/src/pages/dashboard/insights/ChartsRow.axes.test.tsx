import { describe, it, expect, vi } from "vitest";
import { cloneElement, type ReactElement } from "react";
import { render } from "@/test/utils";
import type { CostCommitPoint } from "@/lib/types";
import { axisWidthForLabels } from "@/lib/chartTicks";
import { CostCommitsMini, CostTrendMini } from "./ChartsRow";

vi.mock("recharts", async (importOriginal) => {
  const actual = await importOriginal<typeof import("recharts")>();
  return {
    ...actual,
    ResponsiveContainer: ({ children }: { children: ReactElement }) =>
      cloneElement(children, { width: 320, height: 132 } as object),
  };
});

const point = (date: string, cost: number, commits: number): CostCommitPoint => ({
  date,
  cost_usd: cost,
  commit_count: commits,
  cost_index: 0,
  commit_index: 0,
} as CostCommitPoint);

const texts = (container: HTMLElement, sel: string) => {
  const m = sel.match(/^(.*?)(?::nth-of-type\((\d)\))?$/)!;
  const axes = Array.from(container.querySelectorAll(m[1]));
  const axis = axes[m[2] ? Number(m[2]) - 1 : 0];
  return axis ? Array.from(axis.querySelectorAll(".recharts-cartesian-axis-tick-value")).map((n) => n.textContent) : [];
};

const renderMini = (data: CostCommitPoint[]) =>
  render(<CostCommitsMini data={data} onExpand={() => {}} />).container;

describe("CostCommitsMini axes", () => {
  const data = [point("2025-10-01", 0, 0), point("2025-10-02", 1.02, 5), point("2025-10-03", 2.05, 10)];

  it("renders first, middle and last date on the X axis", () => {
    const c = renderMini(data);
    expect(texts(c, ".recharts-xAxis")).toEqual(["Oct 1, 2025", "Oct 2, 2025", "Oct 3, 2025"]);
  });

  it("renders the cost axis in dollars from 0 to the top value", () => {
    const c = renderMini(data);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00", "$1.03", "$2.05"]);
  });

  it("renders the count axis from 0 to the top value", () => {
    const c = renderMini(data);
    expect(texts(c, ".recharts-yAxis:nth-of-type(2)")).toEqual(["0", "5", "10"]);
  });

  it("keeps the count axis floor at 1 when all output is zero", () => {
    const c = renderMini([point("2025-10-01", 1, 0), point("2025-10-02", 2, 0)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(2)")).toEqual(["0", "1"]);
  });

  it("shows one date and both axes for a single point", () => {
    const c = renderMini([point("2025-10-01", 3, 4)]);
    expect(texts(c, ".recharts-xAxis")).toHaveLength(1);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00", "$1.50", "$3.00"]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(2)")).toEqual(["0", "2", "4"]);
  });

  it("does not crash and shows no axis labels without data", () => {
    const c = renderMini([]);
    expect(texts(c, ".recharts-xAxis")).toEqual([]);
    expect(c.querySelectorAll(".recharts-yAxis .recharts-cartesian-axis-tick-value")).toHaveLength(0);
  });

  it("formats long cost values with thousands separators", () => {
    const c = renderMini([point("2025-10-01", 1, 1), point("2025-10-02", 12345.67, 1)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toContain("$12,345.67");
  });

  const costAxisWidth = (c: HTMLElement) =>
    Number(c.querySelector(".recharts-yAxis")!.querySelector("rect, .recharts-cartesian-axis-tick-value")!.getAttribute("width"));

  it("shows sub-$0.001 costs in full and widens the axis to fit them", () => {
    const c = renderMini([point("2025-10-01", 0, 1), point("2025-10-02", 0.000004, 2)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00", "$0.000002", "$0.000004"]);
    const expected = axisWidthForLabels(["$0.000002", "$0.000004"], { min: 60 });
    expect(expected).toBeGreaterThan(60);
    expect(costAxisWidth(c)).toBeGreaterThanOrEqual(expected);
  });

  it("shows 4-decimal costs under $0.01", () => {
    const c = renderMini([point("2025-10-01", 0, 1), point("2025-10-02", 0.0042, 2)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00", "$0.0021", "$0.0042"]);
  });

  it("keeps three distinct ticks for a mixed range", () => {
    const c = renderMini([point("2025-10-01", 0.000004, 1), point("2025-10-02", 1234.5, 2)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00", "$617.25", "$1,234.50"]);
  });

  it("keeps the minimum width for zero spend", () => {
    const c = renderMini([point("2025-10-01", 0, 1), point("2025-10-02", 0, 2)]);
    expect(texts(c, ".recharts-yAxis:nth-of-type(1)")).toEqual(["$0.00"]);
    expect(costAxisWidth(c)).toBe(60);
  });
});

describe("CostTrendMini date axis", () => {
  it("renders first and last date", () => {
    const { container } = render(
      <CostTrendMini
        data={[
          { date: "2025-10-01", billed_cost_usd: 1, derived_cost_usd: 1 },
          { date: "2025-10-02", billed_cost_usd: 2, derived_cost_usd: 2 },
        ] as never}
        onExpand={() => {}}
      />,
    );
    expect(texts(container, ".recharts-xAxis")).toEqual(["Oct 1, 2025", "Oct 2, 2025"]);
  });
});
