import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { EventDrawer } from "./EventDrawer";
import type { ToolEvent } from "@/lib/types";

const mockCurrentOrg = { id: "org-1", role: "owner" };

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: mockCurrentOrg, currentRole: "owner" }),
}));

vi.mock("@/components/ui/risk-badge", () => ({
  RiskBadge: ({ level }: { level: string }) => (
    <span data-testid="risk-badge">{level}</span>
  ),
}));

vi.mock("@/lib/riskLevel", () => ({
  normalizeRiskLevel: (v: string | null | undefined) => v ?? "none",
}));

vi.mock("./RecentCommitDetail", () => ({
  RecentCommitDetail: () => <div data-testid="recent-commit-detail" />,
}));

vi.mock("@/lib/recentCommitEvent", () => ({
  parseRecentCommitFields: () => null,
}));

const mockUseEvent = vi.fn();
vi.mock("@/hooks/useApi", () => ({
  useEvent: (...args: unknown[]) => mockUseEvent(...args),
}));

const baseEvent: ToolEvent = {
  id: "evt-1",
  toolName: "claude_code",
  eventType: "prompt_sent",
  attribution: "direct",
  riskLevel: "low",
  costUsd: 0.0042,
  inputTokens: 400,
  outputTokens: 300,
  model: "claude-opus-4",
  securityFindings: [],
  user: { id: "u-1", email: "dev@example.com", name: "Dev User" },
  project: { id: "proj-1", name: "My Project" },
  createdAt: "2026-06-10T14:30:00Z",
  occurredAt: "2026-06-10T14:30:00Z",
};

function renderDrawer(event: Partial<ToolEvent> = {}) {
  mockUseEvent.mockReturnValue({ data: { ...baseEvent, ...event }, isLoading: false });
  return render(
    <MemoryRouter>
      <EventDrawer eventId="evt-1" open onOpenChange={vi.fn()} />
    </MemoryRouter>
  );
}

beforeEach(() => {
  mockUseEvent.mockReset();
});

describe("EventDrawer token display", () => {
  it("shows Tokens In and Tokens Out as separate rows", () => {
    renderDrawer({ inputTokens: 400, outputTokens: 300 });
    expect(screen.getByText("Tokens In")).toBeInTheDocument();
    expect(screen.getByText("Tokens Out")).toBeInTheDocument();
  });

  it("does not show a combined Tokens row", () => {
    renderDrawer({ inputTokens: 400, outputTokens: 300 });
    expect(screen.queryByText(/^Tokens$/)).not.toBeInTheDocument();
  });

  it("formats Tokens In with formatTokens", () => {
    renderDrawer({ inputTokens: 1500, outputTokens: 500 });
    expect(screen.getByText("1.5K")).toBeInTheDocument();
  });

  it("formats Tokens Out with formatTokens", () => {
    renderDrawer({ inputTokens: 100, outputTokens: 2000 });
    expect(screen.getByText("2.0K")).toBeInTheDocument();
  });

  it("shows dash when inputTokens is null", () => {
    renderDrawer({ inputTokens: null, outputTokens: 300 });
    const rows = screen.getAllByText("—");
    expect(rows.length).toBeGreaterThanOrEqual(1);
  });

  it("shows dash when outputTokens is null", () => {
    renderDrawer({ inputTokens: 400, outputTokens: null });
    const rows = screen.getAllByText("—");
    expect(rows.length).toBeGreaterThanOrEqual(1);
  });

  it("shows Cache Read Tokens and Cache Write Tokens as separate rows (AIX-752)", () => {
    renderDrawer({ cacheReadTokens: 12500, cacheWriteTokens: 3200 });
    expect(screen.getByText("Cache Read Tokens")).toBeInTheDocument();
    expect(screen.getByText("Cache Write Tokens")).toBeInTheDocument();
    expect(screen.getByText("12.5K")).toBeInTheDocument();
    expect(screen.getByText("3.2K")).toBeInTheDocument();
  });

  it("shows dash for cache tokens only when genuinely absent, not on 0 (AIX-752)", () => {
    renderDrawer({});
    expect(screen.getByText("Cache Read Tokens")).toBeInTheDocument();
    expect(screen.getByText("Cache Write Tokens")).toBeInTheDocument();
    const rows = screen.getAllByText("—");
    expect(rows.length).toBeGreaterThanOrEqual(2);
  });

  it("renders — for NULL tokens and NULL cost, never null or $0.00 (FLOW-140)", () => {
    renderDrawer({
      costUsd: null,
      inputTokens: null,
      outputTokens: null,
      cacheReadTokens: null,
      cacheWriteTokens: null,
    });
    expect(screen.queryByText("null")).not.toBeInTheDocument();
    expect(screen.queryByText("$0.00")).not.toBeInTheDocument();
    expect(screen.getByText("Token counts were not reported for this event.")).toBeInTheDocument();
  });

  it("shows the cost basis caption for an Aixle Flow event (FLOW-140)", () => {
    renderDrawer({ costUsd: 1.5, costBasis: "estimated" });
    expect(screen.getByText("Estimated")).toBeInTheDocument();
  });

  it("shows a real 0 for cache tokens rather than a dash (AIX-752)", () => {
    renderDrawer({ cacheReadTokens: 0, cacheWriteTokens: 0 });
    expect(screen.getAllByText("0").length).toBeGreaterThanOrEqual(2);
  });
});

describe("EventDrawer model display (FLOW-261)", () => {
  it("shows the Model label and value exactly once", () => {
    renderDrawer({ model: "claude-sonnet-4-5" });
    expect(screen.getAllByText("Model")).toHaveLength(1);
    expect(screen.getAllByText("claude-sonnet-4-5")).toHaveLength(1);
  });

  it.each(["unknown", null])("shows one Model row with a dash when model is %s", (model) => {
    renderDrawer({ model: model as unknown as string });
    expect(screen.getAllByText("Model")).toHaveLength(1);
    expect(screen.queryByText("unknown")).not.toBeInTheDocument();
  });
});

describe("EventDrawer time and unmatched author display", () => {
  it("displays occurredAt rather than createdAt (ingestion time) in the Time row", () => {
    renderDrawer({
      createdAt: "2026-07-02T00:53:00Z",
      occurredAt: "2026-06-15T09:00:00Z",
    });
    const expected = new Date("2026-06-15T09:00:00Z").toLocaleString("en-US", {
      dateStyle: "medium",
      timeStyle: "short",
    });
    expect(screen.getAllByText(new RegExp(expected)).length).toBeGreaterThan(0);
  });

  it("falls back to occurredAt || createdAt when occurredAt is missing", () => {
    renderDrawer({ createdAt: "2026-07-02T00:53:00Z", occurredAt: undefined as unknown as string });
    const expected = new Date("2026-07-02T00:53:00Z").toLocaleString("en-US", {
      dateStyle: "medium",
      timeStyle: "short",
    });
    expect(screen.getAllByText(new RegExp(expected)).length).toBeGreaterThan(0);
  });

  it("labels an unmatched commit Unattributed with the git author as a hint", () => {
    renderDrawer({
      user: null,
      unmatchedAuthor: { name: "Margaret Hamilton", login: "mhamilton" },
    });
    expect(screen.getByText("Unattributed")).toBeInTheDocument();
    expect(screen.getByText("git: Margaret Hamilton")).toBeInTheDocument();
  });

  it("does not read the author straight from metadata", () => {
    renderDrawer({
      user: null,
      unmatchedAuthor: null,
      metadata: { author_name: "Masked Author", git_author_email: "masked@example.com" },
    });
    expect(screen.getByText("Unattributed")).toBeInTheDocument();
    expect(screen.queryByText(/Masked Author/)).not.toBeInTheDocument();
    expect(screen.queryByText(/masked@example.com/)).not.toBeInTheDocument();
  });

  it("shows Unattributed when there is no user and no git author", () => {
    renderDrawer({ user: null, metadata: {} });
    expect(screen.getByText("Unattributed")).toBeInTheDocument();
  });

  it("shows Untracked, not Unattributed, for an untracked Flow row (FLOW-140)", () => {
    renderDrawer({ user: null, metadata: {}, attribution: "untracked" });
    expect(screen.getByText("Untracked")).toBeInTheDocument();
    expect(screen.queryByText("Unattributed")).not.toBeInTheDocument();
  });
});

describe("EventDrawer repository display (AIX-860)", () => {
  it("shows the linked repository full name with a safe link", () => {
    renderDrawer({
      repository: {
        id: "repo-1",
        fullName: "acme/mobile-app",
        url: "https://github.com/acme/mobile-app",
      },
    });
    const link = screen.getByRole("link", { name: "acme/mobile-app" });
    expect(link).toHaveAttribute("href", "https://github.com/acme/mobile-app");
  });

  it("falls back to metadata.repo_name when no repository is linked", () => {
    renderDrawer({ repository: null, metadata: { repo_name: "acme/backend" } });
    expect(screen.getByText("acme/backend")).toBeInTheDocument();
  });

  it("does not show the project git remote url as the event repository (AIX-859)", () => {
    renderDrawer({
      repository: null,
      metadata: {},
      project: { id: "proj-1", name: "My Project", gitRemoteUrl: "https://github.com/acme/web.git" },
    });
    expect(screen.queryByText("https://github.com/acme/web.git")).not.toBeInTheDocument();
    expect(screen.getByText("None")).toBeInTheDocument();
  });

  it("shows None when there is no repository signal at all", () => {
    renderDrawer({ repository: null, metadata: {}, project: { id: "proj-1", name: "My Project" } });
    expect(screen.getByText("Repository")).toBeInTheDocument();
    expect(screen.getByText("None")).toBeInTheDocument();
  });
});

describe("EventDrawer graceful empty prompt (AIX-511)", () => {
  it("commit event shows only Metadata tab, no Sanitized prompt tab", () => {
    renderDrawer({ eventType: "commit", metadata: {} });
    expect(screen.queryByRole("tab", { name: /sanitized/i })).not.toBeInTheDocument();
    expect(screen.getByRole("tab", { name: /metadata/i })).toBeInTheDocument();
    expect(screen.queryByText("No content available")).not.toBeInTheDocument();
  });

  it("chat event with no text shows placeholder, not blank block", () => {
    renderDrawer({ eventType: "chat", eventText: null });
    expect(screen.getByRole("tab", { name: /prompt/i })).toBeInTheDocument();
    expect(screen.getAllByText(/prompt capture is not enabled/i).length).toBeGreaterThanOrEqual(1);
    expect(screen.queryByText("No content available")).not.toBeInTheDocument();
  });
});

// AIX-861: the full-page link keeps the project scope so a non-contributor
// author stays Unattributed after "Open in full page".
describe("EventDrawer full-page link", () => {
  function fullPageHref(projectId?: string) {
    mockUseEvent.mockReturnValue({ data: baseEvent, isLoading: false });
    render(
      <MemoryRouter>
        <EventDrawer eventId="evt-1" open onOpenChange={vi.fn()} projectId={projectId} />
      </MemoryRouter>
    );
    return screen.getByText("Open in full page").closest("a")?.getAttribute("href");
  }

  it("carries projectId when opened from a project", () => {
    expect(fullPageHref("proj-1")).toBe("/events/evt-1?projectId=proj-1");
    expect(mockUseEvent).toHaveBeenCalledWith(expect.any(String), "evt-1", "proj-1");
  });

  it("links to the org-level page otherwise", () => {
    expect(fullPageHref()).toBe("/events/evt-1");
  });
});

describe("EventDrawer Aixle Flow mark", () => {
  it("marks an event received from Aixle Flow in the header", () => {
    renderDrawer({ ingestChannel: "partner" });
    expect(screen.getByLabelText("Source: Aixle Flow")).toBeInTheDocument();
  });

  it("does not mark an OTLP event", () => {
    renderDrawer({ ingestChannel: "otlp" });
    expect(screen.queryByLabelText("Source: Aixle Flow")).not.toBeInTheDocument();
  });
});
