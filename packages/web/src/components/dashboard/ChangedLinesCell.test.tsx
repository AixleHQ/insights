import { describe, expect, it } from "vitest";
import { render, screen } from "@testing-library/react";
import { ChangedLinesCell } from "./ChangedLinesCell";

describe("ChangedLinesCell", () => {
  it("shows an exact count without a marker", () => {
    render(<ChangedLinesCell value={1234} partial={false} />);
    expect(screen.getByText("1,234")).toBeInTheDocument();
  });

  it("shows a dash for zero lines when the figure is exact", () => {
    render(<ChangedLinesCell value={0} partial={false} />);
    expect(screen.getByText("—")).toBeInTheDocument();
  });

  it("prefixes a partial count with ~ and explains it in a tooltip", () => {
    render(<ChangedLinesCell value={42} partial />);
    const cell = screen.getByText("~42");
    expect(cell).toHaveAttribute("title", expect.stringMatching(/lower bound/));
  });

  it("shows ~0 instead of a dash when every commit is partial", () => {
    render(<ChangedLinesCell value={0} partial />);
    expect(screen.getByText("~0")).toBeInTheDocument();
    expect(screen.queryByText("—")).not.toBeInTheDocument();
  });
});
