import { describe, it, expect, vi, beforeEach, type Mock } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { EventFilters, type EventFiltersState } from "./EventFilters";
import { resolveRepositoryId } from "@/lib/eventRepositoryFilter";
import type { ProjectRepository } from "@/hooks/useApi";
import { CANONICAL_TOOL_NAMES, type EventsToolFilterOption } from "@/lib/eventsToolFilters";
import { humanizeToolName } from "@/lib/utils";
import { EVENT_TYPES, EVENT_TYPE_META } from "@/lib/event-types";

async function pick(user: ReturnType<typeof userEvent.setup>, el: HTMLElement) {
  el.focus();
  await user.keyboard("{Enter}");
}

describe("EventFilters", () => {
  const defaultTools: EventsToolFilterOption[] = [
    { value: "claude_code", label: "Claude Code" },
    { value: "cursor", label: "Cursor" },
    { value: "github_copilot", label: "GitHub Copilot" },
    { value: "windsurf", label: "Windsurf" },
  ];
  let mockOnFiltersChange: Mock<(filters: EventFiltersState) => void>;
  let defaultFilters: EventFiltersState;

  beforeEach(() => {
    mockOnFiltersChange = vi.fn();
    defaultFilters = {};
  });

  const renderFilters = (
    filters: EventFiltersState = defaultFilters,
    tools: readonly EventsToolFilterOption[] = defaultTools
  ) => {
    return render(
      <EventFilters
        filters={filters}
        onFiltersChange={mockOnFiltersChange}
        tools={tools}
      />
    );
  };

  describe("Initial Render", () => {
    it("renders the search input", () => {
      renderFilters();
      expect(screen.getByPlaceholderText("Search")).toBeInTheDocument();
    });

    it("renders the Filter button", () => {
      renderFilters();
      expect(screen.getByRole("button", { name: "Filter" })).toBeInTheDocument();
    });

    it("does not show active filters section when no filters", () => {
      renderFilters();
      expect(screen.queryByText("Active filters:")).not.toBeInTheDocument();
    });

    it("renders with empty tools array", () => {
      renderFilters({}, []);
      expect(screen.getByRole("button", { name: "Filter" })).toBeInTheDocument();
    });

    it("shows ⌘K shortcut hint on empty search", () => {
      renderFilters();
      // SearchBar renders Lucide Command icon + K (same as global header)
      expect(screen.getByText("K")).toBeInTheDocument();
    });
  });

  describe("Search Input", () => {
    it("calls onFiltersChange when typing", async () => {
      const user = userEvent.setup();
      renderFilters();

      const searchInput = screen.getByPlaceholderText("Search");
      await user.type(searchInput, "a");

      expect(mockOnFiltersChange).toHaveBeenCalled();
      const calls = mockOnFiltersChange.mock.calls;
      expect(calls[calls.length - 1][0]).toHaveProperty("search");
    });

    it("displays the current search value", () => {
      renderFilters({ search: "existing search" });

      const searchInput = screen.getByPlaceholderText("Search") as HTMLInputElement;
      expect(searchInput.value).toBe("existing search");
    });

    it("shows clear button when search has value", () => {
      renderFilters({ search: "test" });
      expect(screen.getByRole("button", { name: /clear search/i })).toBeInTheDocument();
    });

    it("clears search when clear button is clicked", async () => {
      const user = userEvent.setup();
      renderFilters({ search: "test" });

      await user.click(screen.getByRole("button", { name: /clear search/i }));
      expect(mockOnFiltersChange).toHaveBeenCalledWith(
        expect.objectContaining({ search: undefined })
      );
    });
  });

  describe("Active Filter Chips", () => {
    it("shows active filters section when tool filter is set", () => {
      renderFilters({ tools: ["claude_code"] });
      expect(screen.getByText("Active filters:")).toBeInTheDocument();
    });

    it("shows tool chip with label and value", () => {
      renderFilters({ tools: ["claude_code"] });
      expect(screen.getByText("Tool:")).toBeInTheDocument();
      expect(screen.getByText("Claude Code")).toBeInTheDocument();
    });

    it("groups multiple tools in a single chip", () => {
      renderFilters({ tools: ["claude_code", "cursor"] });
      expect(screen.getByText("Tool:")).toBeInTheDocument();
      expect(screen.getByText("Claude Code, Cursor")).toBeInTheDocument();
    });

    it("shows risk chip with label and value", () => {
      renderFilters({ riskLevels: ["critical"] });
      expect(screen.getByText("Risk:")).toBeInTheDocument();
      expect(screen.getByText("Critical")).toBeInTheDocument();
    });

    it("groups multiple risk levels in a single chip", () => {
      renderFilters({ riskLevels: ["high", "medium"] });
      expect(screen.getByText("Risk:")).toBeInTheDocument();
      expect(screen.getByText("High, Medium")).toBeInTheDocument();
    });

    it("shows event type chip when type is selected", () => {
      renderFilters({ eventTypes: ["completion"] });
      expect(screen.getByText("Type:")).toBeInTheDocument();
    });

    it("shows date chip when date filter is set", () => {
      renderFilters({ dateFrom: "2024-01-15", dateTo: "2024-01-20" });
      expect(screen.getByText("Date:")).toBeInTheDocument();
    });

    it("shows multiple chips when multiple filter categories active", () => {
      renderFilters({
        tools: ["claude_code"],
        riskLevels: ["high"],
        eventTypes: ["completion"],
      });

      expect(screen.getByText("Tool:")).toBeInTheDocument();
      expect(screen.getByText("Risk:")).toBeInTheDocument();
      expect(screen.getByText("Type:")).toBeInTheDocument();
    });

    it("removes tool filter when chip remove button clicked", async () => {
      const user = userEvent.setup();
      renderFilters({ tools: ["claude_code"] });

      await user.click(screen.getByRole("button", { name: /remove tool filter/i }));
      expect(mockOnFiltersChange).toHaveBeenCalledWith(
        expect.objectContaining({ tools: undefined })
      );
    });

    it("removes risk filter when chip remove button clicked", async () => {
      const user = userEvent.setup();
      renderFilters({ riskLevels: ["high"] });

      await user.click(screen.getByRole("button", { name: /remove risk filter/i }));
      expect(mockOnFiltersChange).toHaveBeenCalledWith(
        expect.objectContaining({ riskLevels: undefined })
      );
    });
  });

  describe("User Filter chip", () => {
    it("shows user chip with userName when userId and userName are set", () => {
      renderFilters({ userId: "user-1", userName: "Jane Doe" });
      expect(screen.getByText("User:")).toBeInTheDocument();
      expect(screen.getByText("Jane Doe")).toBeInTheDocument();
    });

    it("removes user filter when chip remove button clicked", async () => {
      const user = userEvent.setup();
      renderFilters({ userId: "user-1", userName: "Jane Doe" });

      await user.click(screen.getByRole("button", { name: /remove user filter/i }));
      expect(mockOnFiltersChange).toHaveBeenCalledWith(
        expect.objectContaining({ userId: undefined, userName: undefined })
      );
    });

    it("shows active filters section when only userId is set", () => {
      renderFilters({ userId: "user-1" });
      expect(screen.getByText("Active filters:")).toBeInTheDocument();
      expect(screen.getByText("user-1")).toBeInTheDocument();
    });
  });

  describe("Filter State Management", () => {
    it("preserves other filters when updating search", async () => {
      const user = userEvent.setup();
      renderFilters({ tools: ["claude_code"], riskLevels: ["high"] });

      const searchInput = screen.getByPlaceholderText("Search");
      await user.type(searchInput, "x");

      const lastCall = mockOnFiltersChange.mock.calls[mockOnFiltersChange.mock.calls.length - 1][0];
      expect(lastCall.tools).toEqual(["claude_code"]);
      expect(lastCall.riskLevels).toEqual(["high"]);
    });
  });

  describe("Custom className", () => {
    it("applies custom className to container", () => {
      const { container } = render(
        <EventFilters
          filters={{}}
          onFiltersChange={mockOnFiltersChange}
          tools={defaultTools}
          className="custom-class"
        />
      );

      expect(container.firstChild).toHaveClass("custom-class");
    });
  });

  describe("Filter value display", () => {
    it("displays all risk level labels correctly in chip", () => {
      const riskLevelValues = [
        { value: "critical", label: "Critical" },
        { value: "high", label: "High" },
        { value: "medium", label: "Medium" },
        { value: "low", label: "Low" },
        { value: "none", label: "None" },
      ];

      riskLevelValues.forEach(({ value, label }) => {
        const { unmount } = renderFilters({ riskLevels: [value] });
        expect(screen.getByText(label)).toBeInTheDocument();
        unmount();
      });
    });
  });

  // AIX-627: every canonical tool and every event type must be reachable
  // through the filter UI, so no data source is silently unfilterable.
  describe("Enum coverage guards", () => {
    const openSubmenu = async (user: ReturnType<typeof userEvent.setup>, name: RegExp) => {
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(await screen.findByRole("menuitem", { name }));
    };

    it("renders a selectable option for every canonical tool", async () => {
      const user = userEvent.setup();
      const canonicalTools: EventsToolFilterOption[] = CANONICAL_TOOL_NAMES.map((value) => ({
        value,
        label: humanizeToolName(value),
      }));
      renderFilters({}, canonicalTools);

      await openSubmenu(user, /^tool$/i);

      for (const tool of canonicalTools) {
        const items = await screen.findAllByRole("menuitemcheckbox", { name: tool.label });
        expect(items.length).toBeGreaterThan(0);
      }
    });

    it("renders a selectable option for every event type", async () => {
      const user = userEvent.setup();
      renderFilters();

      await openSubmenu(user, /^event type$/i);

      for (const type of EVENT_TYPES) {
        const label = EVENT_TYPE_META[type].label;
        const items = await screen.findAllByRole("menuitemcheckbox", { name: label });
        expect(items.length).toBeGreaterThan(0);
      }
    });

    it("covers exactly the 34 backend event types (tripwire on enum drift)", () => {
      // Mirror of ToolEvent::EVENT_TYPES (packages/api/app/models/tool_event.rb).
      const EXPECTED_EVENT_TYPES = [
        "chat",
        "completion",
        "edit",
        "commit",
        "review",
        "test",
        "debug",
        "refactor",
        "documentation",
        "other",
        "issue",
        "comment",
        "sprint",
        "tool_use",
        "tool_decision",
        "api_request",
        "user_prompt",
        "assistant_response",
        "mcp_server_connection",
        "plugin_loaded",
        "hook_registered",
        "subagent_completed",
        "api_error",
        "api_retries_exhausted",
        "compaction",
        "hook_execution_start",
        "hook_execution_complete",
        "retention_sweep",
        "skill_activated",
        "transport",
        "startup_phase",
        "turn_ttft",
        "semantic_duplicate",
        "model_routing",
      ];
      expect([...EVENT_TYPES].sort()).toEqual([...EXPECTED_EVENT_TYPES].sort());
    });
  });

  describe("Toolbar layout (FLOW-334)", () => {
    it("puts Filter first in the actions cluster, with trailing content after it", () => {
      render(
        <EventFilters
          filters={defaultFilters}
          onFiltersChange={mockOnFiltersChange}
          tools={defaultTools}
          trailing={<button type="button">Export</button>}
        />
      );
      const actions = screen.getByTestId("event-filters-actions");
      const filter = screen.getByRole("button", { name: "Filter" });
      const exportBtn = screen.getByRole("button", { name: "Export" });
      expect(actions.firstElementChild).toBe(filter);
      expect(actions).toContainElement(exportBtn);
      expect(filter.compareDocumentPosition(exportBtn) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
      const search = screen.getByPlaceholderText("Search");
      expect(actions).not.toContainElement(search);
      expect(search.compareDocumentPosition(actions) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });

    it("renders the hint on its own row outside the actions cluster", () => {
      render(
        <EventFilters
          filters={defaultFilters}
          onFiltersChange={mockOnFiltersChange}
          tools={defaultTools}
          trailing={<button type="button">Export</button>}
          hint={<p>Exports are limited</p>}
        />
      );
      const actions = screen.getByTestId("event-filters-actions");
      const hint = screen.getByTestId("event-filters-hint");
      expect(actions).not.toContainElement(hint);
      expect(actions.children).toHaveLength(2);
      expect(actions.compareDocumentPosition(hint) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });

    it("contains only Filter when there is no trailing content", () => {
      renderFilters();
      const actions = screen.getByTestId("event-filters-actions");
      expect(actions.children).toHaveLength(1);
      expect(actions.firstElementChild).toBe(screen.getByRole("button", { name: "Filter" }));
    });

    it("keeps the actions cluster before the active-filter chips", () => {
      renderFilters({ tools: ["cursor"] });
      const actions = screen.getByTestId("event-filters-actions");
      const chips = screen.getByText("Active filters:");
      expect(actions.compareDocumentPosition(chips) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });
  });

  describe("Repository filter", () => {
    const mkRepo = (id: string, fullName: string) => ({ id, name: fullName, fullName }) as ProjectRepository;
    const repos = [mkRepo("r1", "org/one"), mkRepo("r2", "org/two")];
    const renderWithRepos = (filters: EventFiltersState, repositories?: ProjectRepository[], projects?: never) =>
      render(
        <EventFilters
          filters={filters}
          onFiltersChange={mockOnFiltersChange}
          tools={defaultTools}
          repositories={repositories}
          projects={projects}
        />
      );

    it("is absent without repositories or with fewer than two", async () => {
      const user = userEvent.setup();
      const { unmount } = renderWithRepos({});
      await user.click(screen.getByRole("button", { name: "Filter" }));
      expect(screen.queryByRole("menuitem", { name: "Repository" })).not.toBeInTheDocument();
      unmount();

      renderWithRepos({}, [repos[0]]);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      expect(screen.queryByRole("menuitem", { name: "Repository" })).not.toBeInTheDocument();
    });

    it("lists repositories with 'No repository' last and selects one", async () => {
      const user = userEvent.setup();
      renderWithRepos({}, repos);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: "Repository" }));
      const items = await screen.findAllByRole("menuitemcheckbox");
      expect(items.map((i) => i.textContent)).toEqual(["org/one", "org/two", "No repository"]);

      await pick(user, items[1]);
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({ repositoryId: "r2" });
    });

    it("selects 'No repository' as the none sentinel and unchecking clears it", async () => {
      const user = userEvent.setup();
      renderWithRepos({}, repos);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: "Repository" }));
      await pick(user, await screen.findByRole("menuitemcheckbox", { name: "No repository" }));
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({ repositoryId: "none" });
    });

    it("unchecking the selected repository clears it", async () => {
      const user = userEvent.setup();
      renderWithRepos({ repositoryId: "r1" }, repos);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: "Repository" }));
      await pick(user, await screen.findByRole("menuitemcheckbox", { name: "org/one" }));
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({ repositoryId: undefined });
    });

    it("renders chips for a repository and for none; removing clears only the repository", async () => {
      const user = userEvent.setup();
      const { unmount } = renderWithRepos({ repositoryId: "r1", tools: ["cursor"] }, repos);
      expect(screen.getByText("org/one")).toBeInTheDocument();
      await user.click(screen.getByRole("button", { name: "Remove Repository filter" }));
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({ repositoryId: undefined, tools: ["cursor"] });
      unmount();

      renderWithRepos({ repositoryId: "none" }, repos);
      expect(screen.getByText("No repository")).toBeInTheDocument();
    });

    it("clear all resets the repository", async () => {
      const user = userEvent.setup();
      renderWithRepos({ repositoryId: "r1" }, repos);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: /clear all filters/i }));
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({});
    });

    it("changing the project selection clears the repository", async () => {
      const user = userEvent.setup();
      const projects = [{ id: "p1", name: "Alpha" }, { id: "p2", name: "Beta" }] as never;
      renderWithRepos({ projectIds: ["p1"], repositoryId: "r1" }, repos, projects);
      await user.click(screen.getByRole("button", { name: "Filter" }));
      await user.click(screen.getByRole("menuitem", { name: "Project" }));
      await pick(user, await screen.findByRole("menuitemcheckbox", { name: "Beta" }));
      expect(mockOnFiltersChange).toHaveBeenLastCalledWith({
        projectIds: ["p1", "p2"],
        repositoryId: undefined,
      });
    });
  });

  describe("resolveRepositoryId", () => {
    const mk = (id: string) => ({ id, name: id, fullName: id }) as ProjectRepository;
    it("keeps valid selections and drops invalid ones", () => {
      const repos = [mk("a"), mk("b")];
      expect(resolveRepositoryId(repos, "a")).toBe("a");
      expect(resolveRepositoryId(repos, "none")).toBe("none");
      expect(resolveRepositoryId(repos, "gone")).toBeUndefined();
      expect(resolveRepositoryId(undefined, "a")).toBeUndefined();
      expect(resolveRepositoryId([mk("a")], "a")).toBeUndefined();
      expect(resolveRepositoryId(repos, undefined)).toBeUndefined();
    });
  });
});
