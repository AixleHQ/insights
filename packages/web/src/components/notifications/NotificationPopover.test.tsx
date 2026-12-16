import { describe, it, expect, vi, beforeEach } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { render } from "@/test/utils";
import { NotificationPopover } from "./NotificationPopover";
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

async function openPopover() {
  const user = userEvent.setup();
  render(<NotificationPopover />);
  await user.click(screen.getByRole("button", { name: /notifications/i }));
  return user;
}

describe("NotificationPopover", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockState.notifications = [];
    mockState.unreadCount = 0;
    mockState.status = "success";
  });

  it("shows the never-fired empty state when the inbox is empty", async () => {
    await openPopover();
    expect(screen.getByText("Nothing has crossed a threshold yet")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Go to Alert Settings" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "View all notifications" })).toHaveAttribute(
      "href",
      "/notifications",
    );
    expect(document.querySelectorAll("[data-slot='separator']")).toHaveLength(2);
  });

  it("shows all-caught-up when every item has been read", async () => {
    const demo = buildDemoNotifications().map((n) => ({ ...n, read: true }));
    mockState.notifications = demo;
    mockState.unreadCount = 0;
    await openPopover();
    expect(screen.getByText("You're all caught up")).toBeInTheDocument();
    expect(screen.queryByText("3 critical risk findings in Atlas")).not.toBeInTheDocument();
  });

  it("lists recent items, unread badge, and mark-all-read", async () => {
    const demo = buildDemoNotifications();
    mockState.notifications = demo;
    mockState.unreadCount = demo.filter((n) => !n.read).length;
    const user = await openPopover();

    expect(screen.getByText("3 critical risk findings in Atlas")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Mark all read" })).toHaveClass("font-bold");
    await user.click(screen.getByRole("button", { name: "Mark all read" }));
    expect(mockState.markAllAsRead).toHaveBeenCalledOnce();
  });

  it("shows +5 on the bell for five unread items", () => {
    mockState.unreadCount = 5;
    render(<NotificationPopover />);
    const badge = screen.getByText("+5");
    expect(badge).toHaveAttribute("data-slot", "unread-badge");
    expect(badge).toHaveClass("-right-2.5", "-top-3.5", "rounded-md", "h-5", "bg-unread-badge", "type-caption");
  });

  it("shows +9 on the bell when unread count exceeds 9", () => {
    mockState.unreadCount = 12;
    render(<NotificationPopover />);
    expect(screen.getByText("+9")).toBeInTheDocument();
  });

  it("shows the error state with retry", async () => {
    mockState.status = "error";
    const user = await openPopover();
    expect(screen.getByText("Couldn't load notifications")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Retry" }));
    expect(mockState.retry).toHaveBeenCalledOnce();
  });

  it("shows a loading skeleton", async () => {
    mockState.status = "loading";
    await openPopover();
    expect(screen.getByTestId("notification-popover-skeleton")).toBeInTheDocument();
  });
});
