import { describe, it, expect, vi } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { render } from "@/test/utils";
import { NotificationEmptyState } from "./NotificationEmptyState";

describe("NotificationEmptyState", () => {
  it("renders the never-fired copy and alert-settings CTA", () => {
    render(<NotificationEmptyState variant="never" />);
    expect(screen.getByText("Nothing has crossed a threshold yet")).toBeInTheDocument();
    expect(document.querySelector("[data-slot='shield-check-icon']")).toBeTruthy();
    expect(
      screen.getByRole("link", { name: "Go to Alert Settings" }),
    ).toHaveAttribute("href", "/settings/alerts");
  });

  it("renders the all-caught-up copy", () => {
    render(<NotificationEmptyState variant="caught-up" />);
    expect(screen.getByText("You're all caught up")).toBeInTheDocument();
    expect(screen.getByText("No unread notifications.")).toBeInTheDocument();
    expect(document.querySelector("[data-slot='checks-icon']")).toBeTruthy();
  });

  it("renders a filtered empty state that can clear filters", async () => {
    const user = userEvent.setup();
    const onClearFilters = vi.fn();
    render(<NotificationEmptyState variant="filtered" onClearFilters={onClearFilters} />);
    await user.click(screen.getByRole("button", { name: "Clear filters" }));
    expect(onClearFilters).toHaveBeenCalledOnce();
  });

  it("renders the error state with retry", async () => {
    const user = userEvent.setup();
    const onRetry = vi.fn();
    render(<NotificationEmptyState variant="error" onRetry={onRetry} />);
    expect(screen.getByText("Couldn't load notifications")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Retry" }));
    expect(onRetry).toHaveBeenCalledOnce();
  });
});
