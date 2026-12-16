import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import { RoleBadge } from "./role-badge";

describe("RoleBadge", () => {
  it("renders the role label", () => {
    render(<RoleBadge role="owner" />);
    expect(screen.getByText("owner")).toBeInTheDocument();
  });

  it("owner: icon has text-warning, outer span does not", () => {
    const { container } = render(<RoleBadge role="owner" />);
    const span = container.firstChild as HTMLElement;
    const icon = span.querySelector("svg");

    // Outer span must NOT carry the role color (text stays neutral)
    expect(span).not.toHaveClass("text-warning");
    // Icon carries the color
    expect(icon).toHaveClass("text-warning");
  });

  it("member: icon has text-success, outer span does not", () => {
    const { container } = render(<RoleBadge role="member" />);
    const span = container.firstChild as HTMLElement;
    const icon = span.querySelector("svg");

    expect(span).not.toHaveClass("text-success");
    expect(icon).toHaveClass("text-success");
  });

  it("viewer: icon has text-muted-foreground, outer span does not override it", () => {
    const { container } = render(<RoleBadge role="viewer" />);
    const span = container.firstChild as HTMLElement;
    const icon = span.querySelector("svg");

    expect(span).not.toHaveClass("text-muted-foreground");
    expect(icon).toHaveClass("text-muted-foreground");
  });

  it("sm size uses smaller icon and caption type", () => {
    const { container } = render(<RoleBadge role="member" size="sm" />);
    const span = container.firstChild as HTMLElement;
    const icon = span.querySelector("svg");

    expect(span).toHaveClass("type-caption");
    expect(icon).toHaveClass("size-3");
  });
});
