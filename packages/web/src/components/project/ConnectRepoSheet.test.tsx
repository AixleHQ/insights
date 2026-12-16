import { describe, it, expect, vi, beforeEach, beforeAll } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { ConnectRepoSheet } from "./ConnectRepoSheet";
import { ApiError } from "@/lib/api";

// Radix UI Select requires these methods in jsdom
beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Test Org", slug: "test-org" },
    isLoading: false,
  }),
}));

const mockMutateAsync = vi.fn();
const mockConnectors = [
  { id: "connector-1", connectorType: "github", externalAccountName: "my-github", isActive: true, status: "connected" },
  { id: "connector-2", connectorType: "gitlab", externalAccountName: "my-gitlab", isActive: true, status: "connected" },
];
const mockAvailableRepos = [
  { externalId: "r1", name: "repo-a", fullName: "org/repo-a", htmlUrl: "https://github.com/org/repo-a", defaultBranch: "main", isPrivate: false, alreadyLinked: false },
  { externalId: "r2", name: "repo-b", fullName: "org/repo-b", htmlUrl: "https://github.com/org/repo-b", defaultBranch: "main", isPrivate: true, alreadyLinked: true },
];

vi.mock("@/hooks/useApi", () => ({
  useConnectors: () => ({ data: mockConnectors }),
  useAvailableRepos: (_orgId: string, connectorId: string, enabled: boolean) => ({
    data: enabled && connectorId ? mockAvailableRepos : [],
    isLoading: false,
  }),
  useConnectRepo: () => ({
    mutateAsync: mockMutateAsync,
  }),
}));

const defaultProps = {
  projectId: "project-1",
  open: true,
  onOpenChange: vi.fn(),
  onSuccess: vi.fn(),
};

function renderSheet(props = {}) {
  return render(<ConnectRepoSheet {...defaultProps} {...props} />);
}

describe("ConnectRepoSheet", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockMutateAsync.mockResolvedValue({});
  });

  it("renders the sheet title", () => {
    renderSheet();
    expect(screen.getByText("Connect Repository")).toBeInTheDocument();
  });

  it("renders the connector dropdown with available accounts", () => {
    renderSheet();
    expect(screen.getByText("Account")).toBeInTheDocument();
    expect(screen.getByRole("combobox")).toBeInTheDocument();
  });

  it("shows provider name and account in each dropdown option", async () => {
    const user = userEvent.setup();
    renderSheet();

    await user.click(screen.getByRole("combobox"));
    expect(screen.getByText("GitHub · my-github")).toBeInTheDocument();
    expect(screen.getByText("GitLab · my-gitlab")).toBeInTheDocument();
  });

  it("shows the repo list after selecting a connector", async () => {
    const user = userEvent.setup();
    renderSheet();

    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByText("GitHub · my-github"));

    await waitFor(() => {
      expect(screen.getByText("org/repo-a")).toBeInTheDocument();
      expect(screen.getByText("org/repo-b")).toBeInTheDocument();
    });
  });

  it("scrolls the body vertically and never horizontally so Close is reachable", () => {
    renderSheet();
    const body = screen.getAllByRole("button", { name: "Close" }).find((b) => b.textContent === "Close")!.parentElement!;
    expect(body).toHaveClass("overflow-y-auto", "overflow-x-hidden", "min-h-0");
    expect(body).not.toHaveClass("overflow-hidden");
  });

  it("keeps a minimum height on the repo list", async () => {
    const user = userEvent.setup();
    renderSheet();

    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByText("GitHub · my-github"));

    const repoButton = await screen.findByText("org/repo-b");
    const list = repoButton.closest("button")!.parentElement!;
    expect(list).toHaveClass("min-h-40", "overflow-y-auto");
  });

  it("marks already-linked repos as disabled", async () => {
    const user = userEvent.setup();
    renderSheet();

    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByText("GitHub · my-github"));

    await waitFor(() => {
      expect(screen.getByText("Linked")).toBeInTheDocument();
    });

    // The already-linked button should be disabled
    const buttons = screen.getAllByRole("button");
    const repoButtons = buttons.filter((b) => b.textContent?.includes("org/repo-b"));
    expect(repoButtons[0]).toBeDisabled();
  });

  it("calls useConnectRepo mutation when clicking an unlinked repo", async () => {
    const user = userEvent.setup();
    renderSheet();

    await user.click(screen.getByRole("combobox"));
    await user.click(screen.getByText("GitHub · my-github"));

    await waitFor(() => {
      expect(screen.getByText("org/repo-a")).toBeInTheDocument();
    });

    // Click the unlinked repo button
    const buttons = screen.getAllByRole("button");
    const repoAButton = buttons.find((b) => b.textContent?.includes("org/repo-a"));
    await user.click(repoAButton!);

    await waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith(
        expect.objectContaining({
          organization_connector_id: "connector-1",
          external_id: "r1",
          name: "repo-a",
          full_name: "org/repo-a",
        })
      );
    });
  });

  describe("Add by git remote URL", () => {
    it("links a repo by remote URL, deriving name and full_name", async () => {
      const user = userEvent.setup();
      renderSheet();

      await user.type(
        screen.getByPlaceholderText("https://github.com/org/repo.git"),
        "https://github.com/org/local-repo.git"
      );
      await user.click(screen.getByRole("button", { name: "Link" }));

      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenCalledWith({
          git_remote_url: "https://github.com/org/local-repo.git",
          name: "local-repo",
          full_name: "org/local-repo",
        });
      });
    });

    it("surfaces a readable inline error on 409 conflict", async () => {
      const user = userEvent.setup();
      mockMutateAsync.mockRejectedValueOnce(
        new ApiError("Conflict", 409, {
          error: "Conflict",
          errors: { git_remote_url: ["is already linked to another project in this scope"] },
        })
      );
      renderSheet();

      await user.type(
        screen.getByPlaceholderText("https://github.com/org/repo.git"),
        "git@github.com:org/dupe.git"
      );
      await user.click(screen.getByRole("button", { name: "Link" }));

      await waitFor(() => {
        expect(
          screen.getByText(/git remote url is already linked to another project in this scope/i)
        ).toBeInTheDocument();
      });
    });

    it("shows a validation hint when the remote URL is invalid", async () => {
      const user = userEvent.setup();
      renderSheet();

      await user.type(screen.getByPlaceholderText("https://github.com/org/repo.git"), "not-a-url");
      await user.click(screen.getByRole("button", { name: "Link" }));

      expect(screen.getByText(/Enter a valid git remote URL/i)).toBeInTheDocument();
      expect(mockMutateAsync).not.toHaveBeenCalled();
    });
  });
});
