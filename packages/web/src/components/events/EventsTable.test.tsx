import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen } from "@testing-library/react";
import { EventsTable, type EventRow } from "./EventsTable";

vi.mock("@/components/ui/risk-badge", () => ({
  RiskBadge: ({ level }: { level: string }) => <span>{level}</span>,
}));

vi.mock("@/lib/riskLevel", () => ({
  normalizeRiskLevel: (value: string | null | undefined) => value ?? "none",
}));

const baseEvent: EventRow = {
  id: "evt-1",
  tool_name: "cursor",
  event_type: "prompt_sent",
  risk_level: "low",
  cost_usd: 0.01,
  token_count: 100,
  project: { name: "Alpha" },
};

describe("EventsTable Tool column", () => {
  it("appends (OTEL) for events ingested via the OTLP channel", () => {
    const events: EventRow[] = [
      {
        ...baseEvent,
        tool_name: "claude_code",
        ingest_channel: "otlp",
      },
    ];

    render(<EventsTable events={events} />);

    expect(screen.getByText("Claude Code (OTEL)")).toBeInTheDocument();
  });

  it("does not append (OTEL) for package-channel events", () => {
    const events: EventRow[] = [
      {
        ...baseEvent,
        tool_name: "claude_code",
        ingest_channel: "package",
      },
    ];

    render(<EventsTable events={events} />);

    expect(screen.getByText("Claude Code")).toBeInTheDocument();
    expect(screen.queryByText("Claude Code (OTEL)")).not.toBeInTheDocument();
  });
});

describe("EventsTable Time column", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-06-22T12:00:00Z"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("shows an absolute date for github_copilot day-granularity events", () => {
    const events: EventRow[] = [
      {
        ...baseEvent,
        id: "copilot-1",
        tool_name: "github_copilot",
        created_at: "2026-06-22T00:00:00Z",
      },
    ];

    render(<EventsTable events={events} />);

    expect(screen.getByText("Jun 22, 2026")).toBeInTheDocument();
    expect(screen.queryByText(/ago/)).not.toBeInTheDocument();
  });

  it("shows relative time for precise-time events", () => {
    const events: EventRow[] = [
      {
        ...baseEvent,
        created_at: "2026-06-22T10:00:00Z",
      },
    ];

    render(<EventsTable events={events} />);

    expect(screen.getByText("2h ago")).toBeInTheDocument();
  });
});

describe("EventsTable Figma layout", () => {
  it("renders Project column and Tokens before Cost", () => {
    render(<EventsTable events={[baseEvent]} />);

    expect(screen.getByText("Alpha")).toBeInTheDocument();

    const headers = screen.getAllByRole("columnheader").map((el) =>
      el.textContent?.replace(/\s+/g, " ").trim()
    );
    // Sortable headers include an icon glyph; match by leading label.
    expect(headers.map((h) => h?.replace(/[^A-Za-z ].*$/, "").trim())).toEqual([
      "Tool",
      "Type",
      "Risk",
      "Project",
      "Time",
      "Tokens",
      "Cost",
    ]);
  });

  it("inserts User between Risk and Project when showUserColumn", () => {
    render(
      <EventsTable
        events={[{ ...baseEvent, user: { email: "a@b.com", name: "Ann" } }]}
        showUserColumn
      />
    );

    const headers = screen.getAllByRole("columnheader").map((el) =>
      el.textContent?.replace(/\s+/g, " ").trim()
    );
    expect(headers.map((h) => h?.replace(/[^A-Za-z ].*$/, "").trim())).toEqual([
      "Tool",
      "Type",
      "Risk",
      "User",
      "Project",
      "Time",
      "Tokens",
      "Cost",
    ]);
  });
});

describe("EventsTable Repository column", () => {
  it("does not render the Repository column by default", () => {
    render(<EventsTable events={[{ ...baseEvent, repository: { id: "r1", fullName: "acme/widget" } }]} />);
    expect(screen.queryByText("Repository")).not.toBeInTheDocument();
    expect(screen.queryByText("acme/widget")).not.toBeInTheDocument();
  });

  it("renders the repository full name when the column is enabled", () => {
    render(
      <EventsTable
        showRepositoryColumn
        events={[{ ...baseEvent, repository: { id: "r1", name: "widget", fullName: "acme/widget" } }]}
      />
    );
    expect(screen.getByText("Repository")).toBeInTheDocument();
    expect(screen.getByText("acme/widget")).toBeInTheDocument();
  });

  it("shows a dash when an event has no repository", () => {
    render(<EventsTable showRepositoryColumn events={[{ ...baseEvent, repository: null }]} />);
    expect(screen.getByText("Repository")).toBeInTheDocument();
    expect(screen.getAllByText("—").length).toBeGreaterThan(0);
  });
});

describe("EventsTable Aixle Flow rows (FLOW-140)", () => {
  it("labels an untracked Flow row Untracked, not the italic Unattributed", () => {
    render(<EventsTable showUserColumn events={[{ ...baseEvent, attribution: "untracked" }]} />);

    expect(screen.getByText("Untracked")).toBeInTheDocument();
    expect(screen.queryByText("Unattributed")).not.toBeInTheDocument();
  });

  it("shows — for unknown tokens and cost and a basis caption for a known one", () => {
    render(
      <EventsTable
        events={[
          { ...baseEvent, id: "a", cost_usd: null, token_count: null },
          { ...baseEvent, id: "b", cost_usd: 2, token_count: 10, cost_basis: "reported" },
        ]}
      />,
    );

    expect(screen.getAllByText("—").length).toBeGreaterThanOrEqual(2);
    expect(screen.queryByText("$0.00")).not.toBeInTheDocument();
    expect(screen.getByText("Reported")).toBeInTheDocument();
  });
});

describe("EventsTable Aixle Flow mark", () => {
  it("marks an event received from Aixle Flow", () => {
    render(<EventsTable events={[{ ...baseEvent, tool_name: "claude_code", ingest_channel: "partner" }]} />);

    expect(screen.getByText("Claude Code")).toBeInTheDocument();
    expect(screen.getByLabelText("Source: Aixle Flow")).toHaveTextContent("Aixle Flow");
  });

  it("does not mark events from other channels", () => {
    render(
      <EventsTable
        events={[
          { ...baseEvent, id: "a", ingest_channel: "otlp" },
          { ...baseEvent, id: "b", ingest_channel: "package" },
          { ...baseEvent, id: "c", ingest_channel: null },
        ]}
      />,
    );

    expect(screen.queryByLabelText("Source: Aixle Flow")).not.toBeInTheDocument();
  });
});

describe("EventsTable cost", () => {
  it("renders an em dash when cost is missing and $0.00 when cost is zero", () => {
    render(
      <EventsTable
        events={[
          { ...baseEvent, id: "missing", cost_usd: undefined },
          { ...baseEvent, id: "zero", cost_usd: 0 },
        ]}
      />
    );

    expect(screen.getByText("—")).toBeInTheDocument();
    expect(screen.getByText("$0.00")).toBeInTheDocument();
  });
});

describe("EventsTable User column", () => {
  it("labels an unmatched commit Unattributed with the git author as a hint", () => {
    const events: EventRow[] = [
      { ...baseEvent, tool_name: "github", user: undefined, unmatched_author: { name: "Line Valds", login: null } },
    ];

    render(<EventsTable events={events} showUserColumn />);

    expect(screen.getByText("Unattributed")).toBeInTheDocument();
    expect(screen.getByText("git: Line Valds")).toBeInTheDocument();
  });
});
