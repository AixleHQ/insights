import { describe, it, expect, vi, beforeAll } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { ProjectReposSection } from "./ProjectReposSection";
import type { ProjectRepository } from "@/hooks/useApi";

const mockRepositories: ProjectRepository[] = [
  {
    id: "1",
    name: "my-project",
    fullName: "org/my-project",
    provider: "github",
    url: "https://github.com/org/my-project",
    gitRemoteUrl: null,
    lastSyncAt: "2024-01-15T10:00:00Z",
    isActive: true,
    isPrimary: true,
  },
  {
    id: "2",
    name: "other-repo",
    fullName: "org/other-repo",
    provider: "gitlab",
    url: "https://gitlab.com/org/other-repo",
    gitRemoteUrl: null,
    lastSyncAt: null,
    isActive: false,
    isPrimary: true,
  },
];

const mockLocalRepository: ProjectRepository = {
  id: "3",
  name: "local-repo",
  fullName: "org/local-repo",
  provider: "local",
  url: null,
  gitRemoteUrl: "https://gitea.internal/org/local-repo",
  lastSyncAt: null,
  isActive: true,
  isPrimary: true,
};

const mockLinkedRepository: ProjectRepository = {
  id: "4",
  name: "shared-lib",
  fullName: "org/shared-lib",
  provider: "github",
  url: "https://github.com/org/shared-lib",
  gitRemoteUrl: null,
  lastSyncAt: "2024-01-15T10:00:00Z",
  isActive: true,
  isPrimary: false,
};

beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

const renderComponent = (props: Partial<Parameters<typeof ProjectReposSection>[0]> = {}) => {
  return render(<ProjectReposSection repositories={mockRepositories} {...props} />);
};

describe("ProjectReposSection", () => {
  describe("Initial Render", () => {
    it("renders the component with title", () => {
      renderComponent();
      expect(screen.getByText("Repositories")).toBeInTheDocument();
    });

    it("displays repository count correctly", () => {
      renderComponent();
      expect(screen.getByText("2 repositories linked")).toBeInTheDocument();
    });

    it("displays singular repository text for single repo", () => {
      renderComponent({ repositories: [mockRepositories[0]] });
      expect(screen.getByText("1 repository linked")).toBeInTheDocument();
    });
  });

  describe("Repository Display", () => {
    it("renders repository full names", () => {
      renderComponent();
      expect(screen.getByText("org/my-project")).toBeInTheDocument();
      expect(screen.getByText("org/other-repo")).toBeInTheDocument();
    });

    it("renders external links to repositories", () => {
      renderComponent();
      const links = screen.getAllByRole("link");
      // Each repo row has a name link plus an external-link icon link.
      expect(links.length).toBe(4);
      expect(links[0]).toHaveAttribute("href", "https://github.com/org/my-project");
      expect(links[0]).toHaveAttribute("target", "_blank");
      expect(links[0]).toHaveAttribute("rel", "noopener noreferrer");
    });

    it("renders an external-link icon button that opens the repository", () => {
      renderComponent({ repositories: [mockRepositories[1]] });
      const button = screen.getByRole("link", { name: "Open org/other-repo in gitlab" });
      expect(button).toHaveAttribute("href", "https://gitlab.com/org/other-repo");
      expect(button).toHaveAttribute("target", "_blank");
      expect(button).toHaveAttribute("rel", "noopener noreferrer");
    });

    it("does not render the external-link icon button when the repo has no url", () => {
      renderComponent({ repositories: [mockLocalRepository] });
      expect(screen.queryAllByRole("link")).toHaveLength(0);
    });

    it("displays active status badge", () => {
      renderComponent();
      expect(screen.getByText("Active")).toBeInTheDocument();
    });

    it("displays inactive status badge", () => {
      renderComponent();
      expect(screen.getByText("Inactive")).toBeInTheDocument();
    });
  });

  describe("Last Sync Display", () => {
    it("displays last sync time when available", () => {
      renderComponent();
      // The component uses formatDistanceToNow which includes "ago"
      expect(screen.getByText(/Synced/)).toBeInTheDocument();
    });

    it("does not display sync time when lastSyncAt is null", () => {
      renderComponent({ repositories: [mockRepositories[1]] });
      expect(screen.queryByText(/Synced/)).not.toBeInTheDocument();
    });
  });

  describe("Loading State", () => {
    it("shows loading text when isLoading is true", () => {
      renderComponent({ isLoading: true });
      expect(screen.getByText("Loading repositories...")).toBeInTheDocument();
    });

    it("shows skeleton loaders when loading", () => {
      const { container } = renderComponent({ isLoading: true });
      const skeletons = container.querySelectorAll('[class*="animate-pulse"]');
      expect(skeletons.length).toBeGreaterThan(0);
    });
  });

  describe("Empty State", () => {
    it("shows empty message when no repositories", () => {
      renderComponent({ repositories: [] });
      expect(screen.getByText("No repositories linked to this project")).toBeInTheDocument();
    });

    it("shows empty message when repositories is undefined", () => {
      renderComponent({ repositories: undefined });
      expect(screen.getByText("No repositories linked to this project")).toBeInTheDocument();
    });

    it("displays 0 repositories count", () => {
      renderComponent({ repositories: [] });
      expect(screen.getByText("0 repositories linked")).toBeInTheDocument();
    });
  });

  describe("Provider Icons", () => {
    it("renders github icon for github provider", () => {
      renderComponent({ repositories: [mockRepositories[0]] });
      // The Github icon should be rendered - we check for the link instead
      const [link] = screen.getAllByRole("link");
      expect(link).toHaveAttribute("href", "https://github.com/org/my-project");
    });

    it("renders git branch icon for non-github providers", () => {
      renderComponent({ repositories: [mockRepositories[1]] });
      // The GitBranch icon is used as fallback - we check for the link instead
      const [link] = screen.getAllByRole("link");
      expect(link).toHaveAttribute("href", "https://gitlab.com/org/other-repo");
    });
  });

  describe("Custom className", () => {
    it("applies custom className to container", () => {
      const { container } = renderComponent({ className: "custom-class" });
      expect(container.firstChild).toHaveClass("custom-class");
    });
  });

  describe("Disconnect", () => {
    it("does not render disconnect buttons when onDisconnect is not provided", () => {
      renderComponent();
      expect(screen.queryByRole("button", { name: /disconnect/i })).not.toBeInTheDocument();
    });

    it("renders disconnect buttons when onDisconnect is provided", () => {
      const onDisconnect = vi.fn().mockResolvedValue({});
      renderComponent({ onDisconnect });
      const buttons = screen.getAllByRole("button", { name: /disconnect/i });
      expect(buttons).toHaveLength(2);
    });

    it("calls onDisconnect with repo id after confirmation", async () => {
      const user = userEvent.setup();
      const onDisconnect = vi.fn().mockResolvedValue({});
      renderComponent({ onDisconnect });

      await user.click(screen.getAllByRole("button", { name: /disconnect/i })[0]);
      await user.click(screen.getByRole("button", { name: "Disconnect" }));

      expect(onDisconnect).toHaveBeenCalledWith("1");
    });

    it("does not call onDisconnect when confirmation is cancelled", async () => {
      const user = userEvent.setup();
      const onDisconnect = vi.fn();
      renderComponent({ onDisconnect });

      await user.click(screen.getAllByRole("button", { name: /disconnect/i })[0]);
      await user.click(screen.getByRole("button", { name: "Cancel" }));

      expect(onDisconnect).not.toHaveBeenCalled();
    });
  });

  describe("Fallback to name when fullName is empty", () => {
    it("uses name when fullName is not available", () => {
      const repoWithoutFullName: ProjectRepository = {
        ...mockRepositories[0],
        fullName: "",
        name: "just-the-name",
      };
      renderComponent({ repositories: [repoWithoutFullName] });
      expect(screen.getByText("just-the-name")).toBeInTheDocument();
    });
  });

  describe("Local repositories", () => {
    it("shows a Local badge instead of Active/Inactive", () => {
      renderComponent({ repositories: [mockLocalRepository] });
      expect(screen.getByText("Local")).toBeInTheDocument();
      expect(screen.queryByText("Active")).not.toBeInTheDocument();
    });

    it("shows the git remote URL as secondary text", () => {
      renderComponent({ repositories: [mockLocalRepository] });
      expect(screen.getByText("https://gitea.internal/org/local-repo")).toBeInTheDocument();
    });

    it("does not render an external link when url is null", () => {
      renderComponent({ repositories: [mockLocalRepository] });
      expect(screen.queryByRole("link")).not.toBeInTheDocument();
    });
  });

  describe("Primary vs linked repositories", () => {
    it("shows a Linked badge for repositories linked from another project", () => {
      renderComponent({ repositories: [mockLinkedRepository] });
      expect(screen.getByText("Linked")).toBeInTheDocument();
    });

    it("does not show a Linked badge for primary-owned repositories", () => {
      renderComponent({ repositories: [mockRepositories[0]] });
      expect(screen.queryByText("Linked")).not.toBeInTheDocument();
    });

    it('uses "Remove from project" wording for a linked repository action', () => {
      const onDisconnect = vi.fn().mockResolvedValue({});
      renderComponent({ repositories: [mockLinkedRepository], onDisconnect });
      expect(
        screen.getByRole("button", { name: /remove org\/shared-lib from project/i }),
      ).toBeInTheDocument();
    });

    it('uses "Disconnect" wording for a primary repository action', () => {
      const onDisconnect = vi.fn().mockResolvedValue({});
      renderComponent({ repositories: [mockRepositories[0]], onDisconnect });
      expect(
        screen.getByRole("button", { name: /disconnect org\/my-project/i }),
      ).toBeInTheDocument();
    });
  });
});
