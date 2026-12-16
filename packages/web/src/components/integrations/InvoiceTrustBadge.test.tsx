import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { InvoiceTrustBadge } from "./InvoiceTrustBadge";

describe("InvoiceTrustBadge", () => {
  it.each([
    ["verified", "Verified", "text-success", "border-success/30"],
    ["forwarded", "Forwarded", "text-warning", "border-warning/30"],
    ["unverified", "Unverified", "text-muted-foreground", "border-border"],
  ] as const)("renders the %s posture with icon and label", (trust, label, textClass, borderClass) => {
    render(<InvoiceTrustBadge trust={trust} />);

    expect(screen.getByText(label)).toBeInTheDocument();
    const badge = screen.getByText(label).closest("span");
    expect(badge).toHaveClass(textClass, borderClass);
    expect(badge?.querySelector("svg")).toBeInTheDocument();
  });
});
