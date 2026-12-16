import { describe, it, expect, vi, beforeEach } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { render } from "@/test/utils";
import { Notifications } from "./Notifications";
import { buildDemoNotifications, type Notification } from "@/lib/notifications";

const mockState = vi.hoisted(() => ({
  notifications: [] as Notification[],
  unreadCount: 0,
  status: "success" as "loading" | "success" | "error",
  markAsRead: vi.fn(),
  markAllAsRead: vi.fn(),
  retry: vi.fn(),
}));

vi.mock("@/contexts/NotificationsContext", () => ({
  useNotifications: () => mockState,
}));

describe("Notifications page", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockState.notifications = [];
    mockState.unreadCount = 0;
    mockState.status = "success";
  });

  it("shows the never-fired empty state", () => {
    render(<Notifications />);
    expect(screen.getByRole("heading", { name: "Notifications" })).toBeInTheDocument();
    expect(screen.getByText("Nothing has crossed a threshold yet")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Alert settings" })).toHaveAttribute(
      "href",
      "/settings/alerts",
    );
  });

  it("groups rows by day and shows lifecycle chips", () => {
    const demo = buildDemoNotifications();
    mockState.notifications = demo;
    mockState.unreadCount = demo.filter((n) => !n.read).length;
    render(<Notifications />);

    expect(screen.getByRole("heading", { name: "Today" })).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Yesterday" })).toBeInTheDocument();
    expect(screen.getByText("3 critical risk findings in Atlas")).toBeInTheDocument();
    expect(screen.getAllByText("Still active").length).toBeGreaterThan(0);
    expect(screen.getByText("Retention purge in 3 days")).toBeInTheDocument();
  });

  it("filters to unread and shows all-caught-up when none remain", async () => {
    const user = userEvent.setup();
    mockState.notifications = buildDemoNotifications().map((n) => ({ ...n, read: true }));
    mockState.unreadCount = 0;
    render(<Notifications />);

    await user.click(screen.getByRole("tab", { name: "Unread" }));
    expect(screen.getByText("You're all caught up")).toBeInTheDocument();
  });

  it("filters by type", async () => {
    const user = userEvent.setup();
    mockState.notifications = buildDemoNotifications();
    mockState.unreadCount = 3;
    render(<Notifications />);

    await user.click(screen.getByRole("combobox", { name: "Filter by type" }));
    await user.click(screen.getByRole("option", { name: "Risk" }));
    expect(screen.getByText("3 critical risk findings in Atlas")).toBeInTheDocument();
    expect(screen.queryByText("Daily cost threshold exceeded")).not.toBeInTheDocument();
  });

  it("shows filtered empty state when a type has no matches", async () => {
    const user = userEvent.setup();
    mockState.notifications = buildDemoNotifications().filter((n) => n.kind !== "token_alert");
    mockState.unreadCount = 2;
    render(<Notifications />);

    await user.click(screen.getByRole("combobox", { name: "Filter by type" }));
    await user.click(screen.getByRole("option", { name: "Tokens" }));
    expect(screen.getByText("No notifications match these filters")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Clear filters" }));
    expect(screen.getByText("3 critical risk findings in Atlas")).toBeInTheDocument();
  });

  it("marks all as read from the toolbar", async () => {
    const user = userEvent.setup();
    mockState.notifications = buildDemoNotifications();
    mockState.unreadCount = 3;
    render(<Notifications />);
    await user.click(screen.getByRole("button", { name: "Mark all read" }));
    expect(mockState.markAllAsRead).toHaveBeenCalledOnce();
  });

  it("retries after a load error", async () => {
    const user = userEvent.setup();
    mockState.status = "error";
    render(<Notifications />);
    await user.click(screen.getByRole("button", { name: "Retry" }));
    expect(mockState.retry).toHaveBeenCalledOnce();
  });
});
