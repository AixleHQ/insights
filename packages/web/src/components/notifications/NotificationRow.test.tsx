import { describe, it, expect, vi } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { render } from "@/test/utils";
import { NotificationRow } from "./NotificationRow";
import { buildDemoNotifications, type Notification } from "@/lib/notifications";

function renderRow(notification: Notification, density: "page" | "popover" = "page") {
  const onSelect = vi.fn();
  const view = render(
    <NotificationRow notification={notification} density={density} onSelect={onSelect} />,
  );
  return { ...view, onSelect };
}

describe("NotificationRow", () => {
  it("renders title, body, scope, relative time, and unread indicator", () => {
    const [risk] = buildDemoNotifications();
    renderRow(risk);

    expect(screen.getByText("3 critical risk findings in Atlas")).toBeInTheDocument();
    expect(screen.getByText("Secrets detected in 2 files, PII in 1")).toBeInTheDocument();
    expect(screen.getByText("/Atlas")).toHaveClass("rounded-md");
    expect(screen.getByText("Still active")).toBeInTheDocument();
    expect(screen.getByText("2m ago")).toBeInTheDocument();
    expect(screen.getByLabelText("Unread")).toBeInTheDocument();
  });

  it("hides the unread dot and shows Resolved on a read, closed alert", () => {
    const resolved = buildDemoNotifications().find((n) => n.id === "demo-token-personal")!;
    resolved.read = true;
    renderRow(resolved);

    expect(screen.queryByLabelText("Unread")).not.toBeInTheDocument();
    expect(screen.getByText("Resolved 2h ago")).toBeInTheDocument();
    expect(screen.getByText("Your usage")).toBeInTheDocument();
  });

  it("omits the lifecycle chip in the popover density", () => {
    const [risk] = buildDemoNotifications();
    renderRow(risk, "popover");

    expect(screen.getByText("/Atlas")).toBeInTheDocument();
    expect(screen.queryByText("Still active")).not.toBeInTheDocument();
  });

  it("marks the row as read when activated", async () => {
    const user = userEvent.setup();
    const [risk] = buildDemoNotifications();
    const { onSelect } = renderRow(risk);

    await user.click(screen.getByRole("link", { name: /critical risk findings/i }));
    expect(onSelect).toHaveBeenCalledWith(risk);
  });
});
