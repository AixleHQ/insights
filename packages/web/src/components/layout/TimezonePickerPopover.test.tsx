import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router";
import { TimezonePickerPopover } from "./TimezonePickerPopover";

function setup(orgTimezone = "America/Chicago") {
  const user = userEvent.setup();
  render(
    <MemoryRouter>
      <TimezonePickerPopover orgTimezone={orgTimezone} />
    </MemoryRouter>,
  );
  return { user };
}

describe("TimezonePickerPopover", () => {
  it("renders a globe button with aria-label Timezone", () => {
    setup();
    expect(screen.getByRole("button", { name: "Timezone" })).toBeInTheDocument();
  });

  it("shows the organization timezone and offset when opened", async () => {
    const { user } = setup("America/Chicago");
    await user.click(screen.getByRole("button", { name: "Timezone" }));
    expect(screen.getByTestId("dashboard-timezone-name")).toHaveTextContent("America/Chicago");
    expect(screen.getByText(/^UTC[+-]\d/)).toBeInTheDocument();
  });

  it("offers no per-viewer override (no search, no reset)", async () => {
    const { user } = setup();
    await user.click(screen.getByRole("button", { name: "Timezone" }));
    expect(screen.queryByPlaceholderText("Search timezone or city…")).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /reset/i })).not.toBeInTheDocument();
  });

  it("falls back to UTC for an invalid zone", async () => {
    const { user } = setup("Not/AZone");
    await user.click(screen.getByRole("button", { name: "Timezone" }));
    expect(screen.getByTestId("dashboard-timezone-name")).toHaveTextContent("UTC");
  });
});
