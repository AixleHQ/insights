import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import { TooltipProvider } from "@/components/ui/tooltip";
import { CliStatusBadge } from "./CliStatusBadge";

function renderBadge(connected: boolean | undefined) {
  return render(
    <TooltipProvider>
      <CliStatusBadge connected={connected} />
    </TooltipProvider>
  );
}

describe("CliStatusBadge", () => {
  it("renders nothing when connected is undefined", () => {
    const { container } = renderBadge(undefined);
    expect(container).toBeEmptyDOMElement();
  });

  describe("Connected", () => {
    it("shows 'Connected' text", () => {
      renderBadge(true);
      expect(screen.getByText("Connected")).toBeInTheDocument();
    });

    it("uses green text color", () => {
      renderBadge(true);
      const badge = screen.getByText("Connected");
      expect(badge).toHaveClass("text-success");
    });

    it("uses neutral border, not colored border", () => {
      renderBadge(true);
      const badge = screen.getByText("Connected");
      expect(badge).toHaveClass("border-border");
      expect(badge).not.toHaveClass("border-success");
    });

    it("uses rounded-lg, not pill shape", () => {
      renderBadge(true);
      const badge = screen.getByText("Connected");
      expect(badge).toHaveClass("rounded-lg");
      expect(badge).not.toHaveClass("rounded-full");
    });
  });

  describe("Not set up", () => {
    it("shows 'Not set up' text", () => {
      renderBadge(false);
      expect(screen.getByText("Not set up")).toBeInTheDocument();
    });

    it("uses warning text color", () => {
      renderBadge(false);
      const badge = screen.getByText("Not set up");
      expect(badge).toHaveClass("text-warning");
    });

    it("uses neutral border, not colored border", () => {
      renderBadge(false);
      const badge = screen.getByText("Not set up");
      expect(badge).toHaveClass("border-border");
      expect(badge).not.toHaveClass("border-warning");
    });

    it("uses rounded-lg, not pill shape", () => {
      renderBadge(false);
      const badge = screen.getByText("Not set up");
      expect(badge).toHaveClass("rounded-lg");
      expect(badge).not.toHaveClass("rounded-full");
    });
  });
});
