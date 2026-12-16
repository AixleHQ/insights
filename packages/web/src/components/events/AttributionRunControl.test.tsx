import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen, act } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { AttributionRunControl } from "./AttributionRunControl";
import type { AttributionRunStatus } from "@/lib/types";

const mockAttributionStatus = vi.fn();
const mockMutate = vi.fn();
const mockRunAttribution = vi.fn();
const mockInvalidate = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useAttributionStatus: () => mockAttributionStatus(),
  useRunAttribution: () => mockRunAttribution(),
  queryKeys: {
    events: {
      unattributed: (id: string) => ["events", "unattributed", id],
      unmappedActors: (id: string) => ["events", "unmapped_actors", id],
    },
  },
}));

vi.mock("@tanstack/react-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-query")>();
  return { ...actual, useQueryClient: () => ({ invalidateQueries: mockInvalidate }) };
});

function status(overrides: Partial<AttributionRunStatus> = {}): AttributionRunStatus {
  return {
    status: "idle",
    requested_at: null,
    started_at: null,
    finished_at: null,
    last_result: null,
    cooldown_until: null,
    ...overrides,
  };
}

const button = () => screen.getByRole("button", { name: /Run attribution now/i });

beforeEach(() => {
  vi.clearAllMocks();
  mockRunAttribution.mockReturnValue({ mutate: mockMutate, isPending: false });
});

afterEach(() => {
  vi.useRealTimers();
});

describe("AttributionRunControl", () => {
  it("says it has not run yet and enqueues a run on click", async () => {
    mockAttributionStatus.mockReturnValue({ data: status() });
    render(<AttributionRunControl orgId="org-1" />);

    expect(screen.getByText("Not run yet")).toBeInTheDocument();
    await userEvent.setup().click(button());
    expect(mockMutate).toHaveBeenCalledOnce();
  });

  it("shows when the last run finished and what it assigned", () => {
    mockAttributionStatus.mockReturnValue({
      data: status({
        finished_at: new Date(Date.now() - 5 * 60_000).toISOString(),
        last_result: { correlated: 12, failed: 3, projects_correlated: 2, error: null },
      }),
    });
    render(<AttributionRunControl orgId="org-1" />);

    expect(screen.getByText("Last run 5 minutes ago · 12 assigned, 2 projects set")).toBeInTheDocument();
    expect(button()).toBeEnabled();
  });

  it("reports a failed last run", () => {
    mockAttributionStatus.mockReturnValue({
      data: status({
        finished_at: new Date(Date.now() - 2 * 3_600_000).toISOString(),
        last_result: { correlated: 0, failed: 0, projects_correlated: 0, error: "ActiveRecord::StatementInvalid" },
      }),
    });
    render(<AttributionRunControl orgId="org-1" />);

    expect(screen.getByText("Last run 2 hours ago · failed")).toBeInTheDocument();
  });

  it.each([
    ["queued", "Queued — starts shortly"],
    ["running", "Matching events…"],
  ] as const)("disables the button while %s", (state, caption) => {
    mockAttributionStatus.mockReturnValue({ data: status({ status: state }) });
    render(<AttributionRunControl orgId="org-1" />);

    expect(screen.getByText(caption)).toBeInTheDocument();
    expect(button()).toBeDisabled();
  });

  it("stays disabled during the cooldown and re-enables when it ends", () => {
    vi.useFakeTimers();
    mockAttributionStatus.mockReturnValue({
      data: status({
        finished_at: new Date().toISOString(),
        cooldown_until: new Date(Date.now() + 30_000).toISOString(),
      }),
    });
    const { rerender } = render(<AttributionRunControl orgId="org-1" />);
    expect(button()).toBeDisabled();

    act(() => {
      vi.advanceTimersByTime(31_000);
    });
    rerender(<AttributionRunControl orgId="org-1" />);
    expect(button()).toBeEnabled();
  });

  it("refreshes the unassigned lists once a run it was watching finishes", () => {
    mockAttributionStatus.mockReturnValue({ data: status({ status: "running" }) });
    const { rerender } = render(<AttributionRunControl orgId="org-1" />);
    expect(mockInvalidate).not.toHaveBeenCalled();

    mockAttributionStatus.mockReturnValue({ data: status({ finished_at: new Date().toISOString() }) });
    rerender(<AttributionRunControl orgId="org-1" />);

    expect(mockInvalidate).toHaveBeenCalledWith({ queryKey: ["events", "unattributed", "org-1"] });
    expect(mockInvalidate).toHaveBeenCalledWith({ queryKey: ["events", "unmapped_actors", "org-1"] });
  });
});
