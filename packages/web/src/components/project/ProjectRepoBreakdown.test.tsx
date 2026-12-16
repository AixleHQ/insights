import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import { ProjectRepoBreakdown } from "./ProjectRepoBreakdown";
import type { ProjectRepositoryStat } from "@/hooks/useApi";

const mockStats: ProjectRepositoryStat[] = [
  {
    repositoryId: "1",
    name: "my-project",
    fullName: "org/my-project",
    gitRemoteUrl: "https://github.com/org/my-project.git",
    isPrimary: true,
    linked: false,
    primaryProject: null,
    eventCount: 1234,
    tokensTotal: 1_200_000,
    costUsd: 1234.56,
    lastEventAt: "2024-01-15T10:00:00Z",
  },
  {
    repositoryId: "2",
    name: null,
    fullName: null,
    gitRemoteUrl: "git@gitlab.com:org/other-repo.git",
    isPrimary: true,
    linked: false,
    primaryProject: null,
    eventCount: 12,
    tokensTotal: 500,
    costUsd: 0,
    lastEventAt: null,
  },
];

const renderComponent = (props: Partial<Parameters<typeof ProjectRepoBreakdown>[0]> = {}) => {
  return render(<ProjectRepoBreakdown stats={mockStats} {...props} />);
};

describe("ProjectRepoBreakdown", () => {
  describe("Rows", () => {
    it("renders a row per repository with its display name", () => {
      renderComponent();
      expect(screen.getByText("org/my-project")).toBeInTheDocument();
      // Falls back to gitRemoteUrl when name/fullName are null
      expect(screen.getByText("git@gitlab.com:org/other-repo.git")).toBeInTheDocument();
    });
  });

  describe("Linked repositories", () => {
    const linkedRow: ProjectRepositoryStat = {
      repositoryId: "3",
      name: "shared-lib",
      fullName: "org/shared-lib",
      gitRemoteUrl: null,
      isPrimary: false,
      linked: true,
      primaryProject: { id: "p1", name: "Core API" },
      eventCount: 7,
      tokensTotal: 70,
      costUsd: 5,
      lastEventAt: null,
    };

    it("labels a linked row with the primary project", () => {
      renderComponent({ stats: [...mockStats, linkedRow] });
      expect(screen.getByText("linked (counted in Core API)")).toBeInTheDocument();
      expect(screen.getAllByText(/^linked/)).toHaveLength(1);
    });

    it("shows plain 'linked' when the repository has no primary project", () => {
      renderComponent({ stats: [{ ...linkedRow, primaryProject: null }] });
      expect(screen.getByText("linked")).toBeInTheDocument();
    });

    it("renders the server-computed primary-only total", () => {
      renderComponent({
        stats: [...mockStats, linkedRow],
        totals: { eventCount: 1246, tokensTotal: 1_200_500, costUsd: 1234.56 },
      });
      expect(screen.getByText("Total (primary repositories only)")).toBeInTheDocument();
      expect(screen.getByText("1,246")).toBeInTheDocument();
    });
  });

  describe("Formatting", () => {
    it("formats cost via the shared formatter", () => {
      renderComponent();
      expect(screen.getByText("$1,234.56")).toBeInTheDocument();
      expect(screen.getByText("$0.00")).toBeInTheDocument();
    });

    it("formats tokens via the shared formatter", () => {
      renderComponent();
      expect(screen.getByText("1.2M")).toBeInTheDocument();
      expect(screen.getByText("500")).toBeInTheDocument();
    });

    it("formats event counts via the shared formatter", () => {
      renderComponent();
      expect(screen.getByText("1,234")).toBeInTheDocument();
      expect(screen.getByText("12")).toBeInTheDocument();
    });
  });

  describe("Loading State", () => {
    it("shows skeleton loaders when loading", () => {
      const { container } = renderComponent({ isLoading: true });
      const skeletons = container.querySelectorAll('[class*="animate-pulse"]');
      expect(skeletons.length).toBeGreaterThan(0);
    });
  });

  describe("Empty State", () => {
    it("shows empty message when stats is empty", () => {
      renderComponent({ stats: [] });
      expect(screen.getByText("No repository usage in this period")).toBeInTheDocument();
    });

    it("shows empty message when stats is undefined", () => {
      renderComponent({ stats: undefined });
      expect(screen.getByText("No repository usage in this period")).toBeInTheDocument();
    });
  });

  describe("Custom className", () => {
    it("applies custom className to container", () => {
      const { container } = renderComponent({ className: "custom-class" });
      expect(container.firstChild).toHaveClass("custom-class");
    });
  });
});
