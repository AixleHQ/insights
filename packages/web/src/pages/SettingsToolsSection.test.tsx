import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen, fireEvent, waitFor, within } from "@testing-library/react";
import { SettingsToolsSection } from "./SettingsToolsSection";
import type { MyToolStatus } from "@/lib/types";

const FIXED_NOW = new Date("2026-11-11T12:00:00.000Z");
const TOKEN = "aixle_otlp_SECRET_TOKEN_VALUE";

const state = vi.hoisted(() => ({
  orgId: "org-1",
  role: "member" as "owner" | "member" | "viewer",
  statusData: undefined as unknown[] | undefined,
  statusPending: false,
  statusError: false,
  projects: [] as { id: string; name: string }[],
  statusCalls: [] as { orgId: string; enabled: boolean }[],
  revealImpl: vi.fn(),
  accounts: [] as unknown[],
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: state.orgId ? { id: state.orgId, name: "Org", slug: "org" } : null,
    currentRole: state.role,
  }),
}));

vi.mock("./ToolAccounts", () => ({ ToolAccounts: () => <div>tool accounts stub</div> }));

vi.mock("@/hooks/useApi", () => ({
  useCurrentUser: () => ({ data: { id: "user-1" } }),
  useProjects: (orgId: string) => ({ data: orgId ? state.projects : undefined }),
  useMyToolStatus: (orgId: string, enabled: boolean) => {
    state.statusCalls.push({ orgId, enabled });
    return {
      data: state.statusData,
      isPending: state.statusPending,
      isError: state.statusError,
    };
  },
  useMyToolAccounts: () => ({ data: state.accounts, isLoading: false, isError: false }),
  useMcpIngestExchange: () => ({ mutateAsync: vi.fn(), isPending: false, isError: false, error: null }),
  useRevealProjectOtelToken: () => ({
    mutateAsync: (args: unknown) => state.revealImpl(args),
    reset: vi.fn(),
    isPending: false,
  }),
}));

function status(partial: Partial<MyToolStatus> & Pick<MyToolStatus, "toolName">): MyToolStatus {
  return { displayName: partial.toolName, accountState: null, lastEventAt: null, ...partial };
}

const ALL_TOOLS = ["claude_code", "cursor", "codex", "gemini_cli", "kiro"] as const;

function setStatuses(overrides: Partial<Record<(typeof ALL_TOOLS)[number], Partial<MyToolStatus>>>) {
  state.statusData = ALL_TOOLS.map((toolName) => status({ toolName, ...overrides[toolName] }));
}

function minutesAgo(n: number) {
  return new Date(FIXED_NOW.getTime() - n * 60_000).toISOString();
}

function row(name: string) {
  return screen.getByTestId(`tool-row-${name}`);
}

const writeText = vi.fn();

beforeEach(() => {
  vi.useFakeTimers({ shouldAdvanceTime: true });
  vi.setSystemTime(FIXED_NOW);
  state.orgId = "org-1";
  state.role = "member";
  state.statusPending = false;
  state.statusError = false;
  state.projects = [{ id: "proj-1", name: "Alpha" }];
  state.statusCalls = [];
  state.accounts = [];
  state.revealImpl = vi.fn().mockResolvedValue({ data: { ingestToken: TOKEN } });
  setStatuses({});
  writeText.mockReset().mockResolvedValue(undefined);
  Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
});

afterEach(() => {
  vi.useRealTimers();
});

describe("SettingsToolsSection", () => {
  it("lists the five tools in order, each with a copyable command", () => {
    render(<SettingsToolsSection />);

    const names = screen.getAllByRole("heading", { level: 3 }).map((h) => h.textContent);
    expect(names).toEqual(["Claude Code", "Cursor", "Codex", "Gemini CLI", "Kiro"]);
    expect(screen.getAllByRole("button", { name: /^copy .* command$/i })).toHaveLength(5);
  });

  it("builds org-aware commands per tool", () => {
    render(<SettingsToolsSection />);

    expect(row("Claude Code")).toHaveTextContent(/init --tool-name claude_code .*--organization-id org-1/);
    expect(row("Cursor")).toHaveTextContent(/init --tool-name cursor .*--organization-id org-1/);
    expect(row("Codex")).toHaveTextContent(/install\.sh \| sh -s -- --tool codex .*--project-id proj-1/);
    expect(row("Gemini CLI")).toHaveTextContent(/--tool gemini-cli/);
    expect(row("Kiro")).toHaveTextContent(/--tool kiro/);
  });

  it("renders each status variant", () => {
    setStatuses({
      claude_code: { lastEventAt: minutesAgo(1) },
      cursor: { lastEventAt: minutesAgo(12) },
      codex: { lastEventAt: minutesAgo(180) },
      gemini_cli: { lastEventAt: minutesAgo(2 * 24 * 60) },
      kiro: {},
    });
    render(<SettingsToolsSection />);

    expect(row("Claude Code")).toHaveTextContent("Sending");
    expect(row("Cursor")).toHaveTextContent("Last event 12 minutes ago");
    expect(row("Codex")).toHaveTextContent("Last event 3 hours ago");
    expect(row("Gemini CLI")).toHaveTextContent("Last event 2 days ago");
    expect(row("Kiro")).toHaveTextContent("Not set up");
  });

  it("reads 'Waiting for first event' for an account row without events", () => {
    setStatuses({ cursor: { accountState: "waiting_for_connection" } });
    render(<SettingsToolsSection />);

    expect(row("Cursor")).toHaveTextContent("Waiting for first event");
    expect(row("Cursor")).not.toHaveTextContent("Sending");
  });

  it("counts a future-dated event as Sending, never a negative age", () => {
    setStatuses({ cursor: { lastEventAt: minutesAgo(-10) } });
    render(<SettingsToolsSection />);

    expect(row("Cursor")).toHaveTextContent("Sending");
  });

  it("shows badge skeletons while status loads but still renders commands", () => {
    state.statusData = undefined;
    state.statusPending = true;
    render(<SettingsToolsSection />);

    expect(screen.getAllByTestId("status-skeleton")).toHaveLength(5);
    expect(row("Claude Code")).toHaveTextContent(/npx -y/);
  });

  it("shows 'Status unavailable' per row when the status request fails; commands still copy", async () => {
    state.statusData = undefined;
    state.statusError = true;
    render(<SettingsToolsSection />);

    expect(screen.getAllByText("Status unavailable")).toHaveLength(5);
    expect(screen.getByText(/couldn't load tool status/i)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Copy Cursor command" }));
    await waitFor(() => expect(writeText).toHaveBeenCalledWith(expect.stringContaining("--tool-name cursor")));
  });

  it("copies the exact command and flashes Copied", async () => {
    render(<SettingsToolsSection />);

    fireEvent.click(screen.getByRole("button", { name: "Copy Kiro command" }));

    await waitFor(() => expect(within(row("Kiro")).getByRole("button")).toHaveTextContent("Copied"));
    expect(writeText).toHaveBeenCalledWith(row("Kiro").querySelector("pre")!.textContent);
  });

  it("handles a refused clipboard write without a stuck Copied label", async () => {
    writeText.mockRejectedValue(new Error("denied"));
    render(<SettingsToolsSection />);

    fireEvent.click(screen.getByRole("button", { name: "Copy Codex command" }));

    expect(await screen.findByText(/couldn't copy/i)).toBeInTheDocument();
    expect(within(row("Codex")).getByRole("button")).toHaveTextContent("Copy command");
  });

  it("omits --project-id and the selector when the org has no projects", () => {
    state.projects = [];
    render(<SettingsToolsSection />);

    expect(screen.queryByLabelText(/project for codex/i)).not.toBeInTheDocument();
    expect(row("Codex")).not.toHaveTextContent("--project-id");
    expect(row("Codex")).toHaveTextContent(/installer will ask which project/i);
  });

  it("follows the current org: command org id changes", () => {
    const { rerender } = render(<SettingsToolsSection />);
    expect(row("Claude Code")).toHaveTextContent("--organization-id org-1");

    state.orgId = "org-2";
    rerender(<SettingsToolsSection />);

    expect(row("Claude Code")).toHaveTextContent("--organization-id org-2");
    expect(state.statusCalls.at(-1)).toEqual({ orgId: "org-2", enabled: true });
  });

  it("falls back to the first project when the selected one disappears", () => {
    state.projects = [
      { id: "proj-1", name: "Alpha" },
      { id: "proj-2", name: "Beta" },
    ];
    const { rerender } = render(<SettingsToolsSection />);
    expect(row("Codex")).toHaveTextContent("--project-id proj-1");

    state.projects = [{ id: "proj-9", name: "Zed" }];
    rerender(<SettingsToolsSection />);

    expect(row("Codex")).toHaveTextContent("--project-id proj-9");
  });

  it("lets a long command wrap (no horizontal page scroll at narrow widths)", () => {
    render(<SettingsToolsSection />);

    const pre = row("Claude Code").querySelector("pre")!;
    expect(pre.className).toMatch(/break-all/);
    expect(pre.className).toMatch(/whitespace-pre-wrap/);
  });

  describe("viewer", () => {
    beforeEach(() => {
      state.role = "viewer";
    });

    it("shows only the permission panel: no commands, no Advanced, status request disabled", () => {
      render(<SettingsToolsSection />);

      expect(screen.getByText(/don't have permission to contribute/i)).toBeInTheDocument();
      expect(screen.queryByText(/npx -y/)).not.toBeInTheDocument();
      expect(screen.queryByText(/advanced: ingest tokens/i)).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /copy .* command/i })).not.toBeInTheDocument();
      expect(state.statusCalls.every((c) => c.enabled === false)).toBe(true);
    });
  });

  it("asks for an organization when none is selected", () => {
    state.orgId = "";
    render(<SettingsToolsSection />);

    expect(screen.getByText(/select an organization to connect your tools/i)).toBeInTheDocument();
  });

  describe("Advanced", () => {
    it.each(["owner", "member"] as const)("is available to %s and collapsed by default", (role) => {
      state.role = role;
      render(<SettingsToolsSection />);

      expect(screen.getByText(/advanced: ingest tokens/i)).toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /reveal otlp token/i })).not.toBeInTheDocument();
      expect(screen.queryByText(/rotate/i)).not.toBeInTheDocument();
      expect(document.body.innerHTML).not.toContain(TOKEN);
    });

    it("reveals the OTLP token after expanding and clears it on collapse", async () => {
      render(<SettingsToolsSection />);
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));

      fireEvent.click(await screen.findByRole("button", { name: /reveal otlp token/i }));
      expect(await screen.findByLabelText("OpenTelemetry token")).toHaveTextContent(TOKEN);
      expect(state.revealImpl).toHaveBeenCalledWith({ projectId: "proj-1" });

      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));
      await waitFor(() => expect(document.body.innerHTML).not.toContain(TOKEN));

      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));
      expect(await screen.findByRole("button", { name: /reveal otlp token/i })).toBeInTheDocument();
      expect(document.body.innerHTML).not.toContain(TOKEN);
    });

    it("clears a revealed token on org switch", async () => {
      const { rerender } = render(<SettingsToolsSection />);
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));
      fireEvent.click(await screen.findByRole("button", { name: /reveal otlp token/i }));
      await screen.findByLabelText("OpenTelemetry token");

      state.orgId = "org-2";
      rerender(<SettingsToolsSection />);

      expect(document.body.innerHTML).not.toContain(TOKEN);
    });

    it("keeps Advanced open and the token visible across a status refresh", async () => {
      const { rerender } = render(<SettingsToolsSection />);
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));
      fireEvent.click(await screen.findByRole("button", { name: /reveal otlp token/i }));
      await screen.findByLabelText("OpenTelemetry token");

      setStatuses({ cursor: { lastEventAt: minutesAgo(1) } });
      rerender(<SettingsToolsSection />);

      expect(screen.getByLabelText("OpenTelemetry token")).toHaveTextContent(TOKEN);
      expect(row("Cursor")).toHaveTextContent("Sending");
    });

    it("surfaces a reveal failure as an alert with no raw error and no token", async () => {
      state.revealImpl = vi.fn().mockRejectedValue(new Error("403 raw backend text"));
      render(<SettingsToolsSection />);
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));

      fireEvent.click(await screen.findByRole("button", { name: /reveal otlp token/i }));

      expect(await screen.findByText("Token not available")).toBeInTheDocument();
      expect(screen.queryByText(/raw backend text/)).not.toBeInTheDocument();
    });

    it("hides the reveal button when the org has no projects", async () => {
      state.projects = [];
      render(<SettingsToolsSection />);
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));

      expect(await screen.findByText(/no projects yet/i)).toBeInTheDocument();
      expect(screen.queryByRole("button", { name: /reveal otlp token/i })).not.toBeInTheDocument();
    });
  });
});
