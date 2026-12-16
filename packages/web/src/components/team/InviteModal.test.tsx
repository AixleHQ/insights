import { describe, it, expect, vi, beforeAll } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { ApiError } from "@/lib/api";
import { InviteModal } from "./InviteModal";

beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

const mockCreateInvitation = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useCreateInvitation: () => ({
    mutateAsync: mockCreateInvitation,
    isPending: false,
  }),
}));

vi.mock("sonner", () => ({
  toast: { success: vi.fn(), error: vi.fn() },
}));

function renderModal(open = true, onOpenChange = vi.fn()) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return render(
    <QueryClientProvider client={queryClient}>
      <InviteModal orgId="org-1" open={open} onOpenChange={onOpenChange} />
    </QueryClientProvider>
  );
}

describe("InviteModal", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockCreateInvitation.mockResolvedValue({});
  });

  it("renders title and fields when open", () => {
    renderModal();
    expect(screen.getByText("Invite Team Members")).toBeInTheDocument();
    expect(screen.getByPlaceholderText("colleague@company.com")).toBeInTheDocument();
    expect(screen.getByText("Select role")).toBeInTheDocument();
  });

  it("title has large bold styling", () => {
    renderModal();
    const title = screen.getByText("Invite Team Members");
    expect(title).toHaveClass("text-2xl", "font-bold");
  });

  it("Cancel button uses secondary variant (filled, not outline)", () => {
    renderModal();
    const cancel = screen.getByRole("button", { name: /cancel/i });
    // secondary variant adds bg-secondary; outline variant adds border + bg-transparent
    expect(cancel).toHaveClass("bg-secondary");
    expect(cancel).not.toHaveClass("border", "bg-transparent");
  });

  it("Send Invite button uses ghost variant (no solid fill)", () => {
    renderModal();
    const sendBtn = screen.getByRole("button", { name: /send invite/i });
    expect(sendBtn).toHaveClass("hover:bg-accent");
    // Must not use the default solid primary background
    expect(sendBtn).not.toHaveClass("bg-primary");
  });

  it("does not render when closed", () => {
    renderModal(false);
    expect(screen.queryByText("Invite Team Members")).not.toBeInTheDocument();
  });

  it("renders disabled Invite Link stub button", () => {
    renderModal();
    const btn = screen.getByRole("button", { name: /invite link/i });
    expect(btn).toBeDisabled();
  });

  it("Send Invite is disabled until email and role are filled", async () => {
    const user = userEvent.setup();
    renderModal();
    const sendBtn = screen.getByRole("button", { name: /send invite/i });
    expect(sendBtn).toBeDisabled();

    await user.type(screen.getByPlaceholderText("colleague@company.com"), "a@b.com");
    expect(sendBtn).toBeDisabled(); // still no role

    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByRole("option", { name: /^Member/ }));
    expect(sendBtn).not.toBeDisabled();
  });

  it("keeps Send Invite disabled for an invalid email", async () => {
    const user = userEvent.setup();
    renderModal();

    await user.type(screen.getByPlaceholderText("colleague@company.com"), "not-an-email");
    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByRole("option", { name: /^Member/ }));

    expect(screen.getByRole("button", { name: /send invite/i })).toBeDisabled();
  });

  it("does not mention billing in the Owner role description", async () => {
    const user = userEvent.setup();
    renderModal();

    await user.click(screen.getByRole("combobox"));
    const owner = screen.getByRole("option", { name: /Owner/ });

    expect(owner).toHaveTextContent(
      "Full control over organization settings and member management"
    );
    expect(owner).not.toHaveTextContent(/billing/i);
  });

  it("shows only the role name in the trigger after selection", async () => {
    const user = userEvent.setup();
    renderModal();

    const trigger = screen.getByRole("combobox");
    await user.click(trigger);
    await user.click(screen.getByRole("option", { name: /^Member/ }));

    expect(trigger).toHaveTextContent("Member");
    expect(trigger).not.toHaveTextContent("View dashboards and contribute to projects");
  });

  it("calls createInvitation and shows success toast on submit", async () => {
    const { toast } = await import("sonner");
    const user = userEvent.setup();
    renderModal();

    await user.type(screen.getByPlaceholderText("colleague@company.com"), "new@example.com");
    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByRole("option", { name: /^Member/ }));
    await user.click(screen.getByRole("button", { name: /send invite/i }));

    await waitFor(() => {
      expect(mockCreateInvitation).toHaveBeenCalledWith({
        orgId: "org-1",
        email: "new@example.com",
        role: "member",
      });
      expect(toast.success).toHaveBeenCalledWith("Invitation sent", {
        description: "An invite has been sent to new@example.com.",
      });
    });
  });

  it("adds a second invite entry when Add another person is clicked", async () => {
    const user = userEvent.setup();
    renderModal();

    await user.click(screen.getByRole("button", { name: /add another person/i }));

    expect(screen.getAllByPlaceholderText("colleague@company.com")).toHaveLength(2);
  });

  it("calls onOpenChange(false) when Cancel is clicked", async () => {
    const onOpenChange = vi.fn();
    const user = userEvent.setup();
    renderModal(true, onOpenChange);

    await user.click(screen.getByRole("button", { name: /cancel/i }));
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("toasts the succeeded email and keeps the failed row on mixed submit", async () => {
    const { toast } = await import("sonner");
    const user = userEvent.setup();
    mockCreateInvitation
      .mockRejectedValueOnce(
        new ApiError("Validation error", 422, {
          errors: { email: ["Email has already been invited to this organization"] },
        })
      )
      .mockResolvedValueOnce({});
    renderModal();

    await user.type(screen.getByPlaceholderText("colleague@company.com"), "fail@example.com");
    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByRole("option", { name: /^Member/ }));

    await user.click(screen.getByRole("button", { name: /add another person/i }));
    const emailInputs = screen.getAllByPlaceholderText("colleague@company.com");
    await user.type(emailInputs[1], "ok@example.com");
    await user.click(screen.getAllByRole("combobox")[1]);
    await user.click(screen.getByRole("option", { name: /^Viewer/ }));

    await user.click(screen.getByRole("button", { name: /send invite/i }));

    await waitFor(() => {
      expect(toast.success).toHaveBeenCalledWith("Invitation sent", {
        description: "An invite has been sent to ok@example.com.",
      });
      expect(toast.error).toHaveBeenCalledWith("Invite failed", {
        description: "Email has already been invited to this organization",
      });
    });

    expect(screen.getByDisplayValue("fail@example.com")).toBeInTheDocument();
    expect(screen.queryByDisplayValue("ok@example.com")).not.toBeInTheDocument();
    expect(screen.getByText("Invite Team Members")).toBeInTheDocument();
  });
});
