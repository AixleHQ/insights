import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, it, expect, beforeEach, vi } from "vitest";
import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { OtelSetupInstructionsDialog } from "./OtelSetupInstructionsDialog";

const hooks = vi.hoisted(() => ({
  accounts: { data: [] as unknown[], isLoading: false, isError: false },
  create: vi.fn(),
  regenerate: vi.fn(),
  createPending: false,
}));

vi.mock("@/hooks/useApi", () => ({
  useProjects: () => ({ data: [{ id: "proj-1", name: "Alpha" }, { id: "proj-2", name: "Beta" }] }),
  useMyToolAccounts: () => hooks.accounts,
  useCreateToolAccount: () => ({ mutateAsync: hooks.create, isPending: hooks.createPending }),
  useRegenerateIngestToken: () => ({ mutateAsync: hooks.regenerate, isPending: false }),
}));

const PERSONAL_TOKEN = `aixle_${"a".repeat(64)}`;

beforeEach(() => {
  hooks.accounts = { data: [], isLoading: false, isError: false };
  hooks.createPending = false;
  hooks.create.mockReset();
  hooks.regenerate.mockReset();
});

function renderDialog(
  props: { projectId?: string; orgId?: string; isViewer?: boolean; token?: string; userId?: string } = {},
) {
  const { token: _token, userId: _userId, ...dialogProps } = props;
  return render(
    <MemoryRouter>
      <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" {...dialogProps} />
    </MemoryRouter>,
  );
}

/** Creates the token through the dialog so snippets carry the real value. */
async function createToken() {
  hooks.create.mockResolvedValue({ data: { ingestToken: PERSONAL_TOKEN } });
  await userEvent.click(screen.getByRole("button", { name: "Create my token" }));
  await screen.findByLabelText("Personal OTEL token");
}

async function openCodexTab() {
  renderDialog();
  await userEvent.click(screen.getByRole("tab", { name: "Codex" }));
}

describe("OtelSetupInstructionsDialog — Codex tab (AIX-774)", () => {
  it("offers a Codex tab alongside Claude Code and Cursor", () => {
    renderDialog();

    expect(screen.getByRole("tab", { name: "Claude Code" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Cursor" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Codex" })).toBeInTheDocument();
  });

  it("points at a named profile file, not just the main ~/.codex/config.toml", async () => {
    await openCodexTab();
    expect(screen.getAllByText("~/.codex/aixle.config.toml", { exact: false }).length)
      .toBeGreaterThan(0);
  });

  it("tells the user to launch Codex with the profile flag, every time", async () => {
    await openCodexTab();
    expect(screen.getByLabelText("Codex profile flag").textContent).toContain("codex -p aixle");
  });

  it("warns against a project-local .codex/ directory, where otel is silently dropped", async () => {
    await openCodexTab();
    const warning = screen.getByText(/silently drops/i).closest("li");
    expect(warning?.textContent).toMatch(/\.codex\//);
  });

  describe("the profile file contents", () => {
    let snippet: string;

    beforeEach(async () => {
      await openCodexTab();
      snippet = screen.getByLabelText("~/.codex/aixle.config.toml contents").textContent ?? "";
    });

    it("spells the endpoint out in full — Codex does not append /v1/logs", () => {
      expect(snippet).toContain("/v1/logs");
      expect(snippet).not.toContain("/api/v1/otel/logs");
    });

    it("declares the exporter as an inline table, not a bare string", () => {
      expect(snippet).toContain("exporter = { otlp-http = {");
      expect(snippet).not.toMatch(/exporter\s*=\s*"otlp-http"/);
    });

    it('uses protocol = "json" so the collector accepts it over HTTP', () => {
      expect(snippet).toContain('protocol = "json"');
    });

    it("attributes the project via the header, since Codex sets no resource attribute", () => {
      expect(snippet).toContain("X-Aixle-Insights-Project-Id");
    });

    it("turns on prompt capture by default", () => {
      expect(snippet).toContain("log_user_prompt = true");
    });

    it("carries the org token placeholder when no token was just minted", () => {
      expect(snippet).toContain("<YOUR_PERSONAL_OTEL_TOKEN>");
    });
  });
});

async function openGeminiCliTab() {
  renderDialog();
  await userEvent.click(screen.getByRole("tab", { name: "Gemini CLI" }));
}

describe("OtelSetupInstructionsDialog — Gemini CLI tab (AIX-775)", () => {
  it("offers a Gemini CLI tab alongside the other three", () => {
    renderDialog();

    expect(screen.getByRole("tab", { name: "Claude Code" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Cursor" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Codex" })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Gemini CLI" })).toBeInTheDocument();
  });

  describe("the settings.json snippet", () => {
    let snippet: string;

    beforeEach(async () => {
      await openGeminiCliTab();
      snippet = screen.getByLabelText(".gemini/settings.json telemetry block").textContent ?? "";
    });

    it("enables telemetry with a local target", () => {
      expect(snippet).toContain('"enabled": true');
      expect(snippet).toContain('"target": "local"');
    });

    it("uses the http protocol, the verified auto-append-path variant", () => {
      expect(snippet).toContain('"otlpProtocol": "http"');
    });

    it("points otlpEndpoint at the collector's base URL, without a hand-appended /v1/logs path", () => {
      expect(snippet).not.toMatch(/\/v1\/logs/);
    });

    it("keeps logPrompts off by default", () => {
      expect(snippet).toContain('"logPrompts": false');
    });
  });

  describe("the .gemini/.env snippet", () => {
    let snippet: string;

    beforeEach(async () => {
      await openGeminiCliTab();
      snippet = screen.getByLabelText(".gemini/.env contents").textContent ?? "";
    });

    it("carries both the Authorization and project-id headers via OTEL_EXPORTER_OTLP_HEADERS", () => {
      expect(snippet).toContain("OTEL_EXPORTER_OTLP_HEADERS=");
      expect(snippet).toContain("Authorization=Bearer");
      expect(snippet).toContain("X-Aixle-Insights-Project-Id=");
    });

    it("carries the org token placeholder when no token was just minted", () => {
      expect(snippet).toContain("<YOUR_PERSONAL_OTEL_TOKEN>");
    });

    it("is a plain KEY=value line, not a shell export command", () => {
      expect(snippet).not.toMatch(/^export /);
    });
  });

  describe("the manual export fallback", () => {
    let snippet: string;

    beforeEach(async () => {
      await openGeminiCliTab();
      snippet = screen.getByLabelText("Gemini CLI OTLP headers environment variable").textContent ?? "";
    });

    it("is the .env line prefixed with export, for a one-off shell session", () => {
      expect(snippet).toMatch(/^export OTEL_EXPORTER_OTLP_HEADERS=/);
    });
  });

  it("explains .gemini/.env requires the workspace to be trusted", async () => {
    await openGeminiCliTab();
    expect(screen.getByText(/trust this folder/i)).toBeInTheDocument();
    expect(screen.getByText(/GEMINI_CLI_TRUST_WORKSPACE/)).toBeInTheDocument();
  });

  it("explains the env var works despite settings.json having no headers field", async () => {
    await openGeminiCliTab();
    expect(screen.getByText(/no field for a custom OTLP header/i)).toBeInTheDocument();
  });
});

describe("OtelSetupInstructionsDialog — org token and user attribution (AIX-788)", () => {
  const TOKEN = PERSONAL_TOKEN;
  const USER_ID = "11111111-2222-3333-4444-555555555555";

  async function openTab(name: string, props: { token?: string; userId?: string } = {}) {
    renderDialog(props);
    if (props.token) await createToken();
    await userEvent.click(screen.getByRole("tab", { name }));
  }

  async function openLegacyClaudeCode(props: { token?: string; userId?: string } = {}) {
    renderDialog(props);
    if (props.token) await createToken();
    await userEvent.click(screen.getByRole("tab", { name: "older than 2.1.282" }));
  }

  it("offers the Claude Code setup as two version tabs, newest first and selected", async () => {
    renderDialog();

    const current = screen.getByRole("tab", { name: "2.1.282 and newer" });
    const legacy = screen.getByRole("tab", { name: "older than 2.1.282" });

    expect(
      current.compareDocumentPosition(legacy) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(current).toHaveAttribute("aria-selected", "true");
    expect(legacy).toHaveAttribute("aria-selected", "false");
    expect(screen.queryByLabelText(".claude/settings.json contents")).toBeNull();

    await userEvent.click(legacy);

    expect(legacy).toHaveAttribute("aria-selected", "true");
    expect(screen.getByLabelText(".claude/settings.json contents")).toBeInTheDocument();
    expect(screen.getByLabelText(".claude/settings.local.json contents")).toBeInTheDocument();
    expect(screen.queryByLabelText(".claude/aixle-project-id contents")).toBeNull();
  });

  it("splits the 2.1.282+ setup into macOS / Linux and Windows tabs", async () => {
    renderDialog();

    const windows = screen.getByRole("tab", { name: "Windows" });
    const unix = screen.getByRole("tab", { name: "macOS / Linux" });

    expect(unix).toHaveAttribute("aria-selected", "true");
    expect(screen.getByLabelText("otel-headers.sh contents")).toBeInTheDocument();
    expect(screen.getByLabelText("~/.claude/settings.json contents (macOS / Linux)")).toBeInTheDocument();
    expect(screen.queryByLabelText("otel-headers.ps1 contents")).toBeNull();
    expect(screen.queryByLabelText("~/.claude/settings.json contents (Windows)")).toBeNull();

    await userEvent.click(windows);

    expect(windows).toHaveAttribute("aria-selected", "true");
    expect(screen.getByLabelText("otel-headers.ps1 contents")).toBeInTheDocument();
    expect(screen.getByLabelText("~/.claude/settings.json contents (Windows)")).toBeInTheDocument();
    expect(screen.queryByLabelText("otel-headers.sh contents")).toBeNull();
  });

  it("offers a Copy cat command button that copies a command creating ~/.aixle/otel-headers.sh", async () => {
    const user = userEvent.setup();
    renderDialog();

    const button = screen.getByRole("button", { name: "Copy cat command" });
    expect(button).toHaveTextContent("Copy cat command");

    await user.click(button);

    const copied = await navigator.clipboard.readText();
    const script = screen.getByLabelText("otel-headers.sh contents").textContent ?? "";
    expect(copied.startsWith("mkdir -p ~/.aixle && cat > ~/.aixle/otel-headers.sh <<'EOF'\n")).toBe(true);
    expect(copied.endsWith("\nEOF")).toBe(true);
    expect(copied).toContain(script);
    expect(screen.getByRole("button", { name: "Copied cat command" })).toHaveTextContent("Copied");

    await user.click(screen.getByRole("tab", { name: "Windows" }));
    expect(screen.queryByRole("button", { name: /cat command/ })).toBeNull();
  });

  it("lists chmod as its own step after creating the script on macOS / Linux only", async () => {
    renderDialog();

    const panel = screen.getByRole("tabpanel", { name: "macOS / Linux" });
    const steps = Array.from(panel.querySelectorAll("p.font-medium")).map((el) => el.textContent);

    expect(steps[0]).toMatch(/^1\. Create the helper script/);
    expect(steps[1]).toBe("2. Make the script executable");
    expect(steps[2]).toMatch(/^3\. ~\/\.claude\/settings\.json/);
    expect(steps[3]).toMatch(/^4\. \.claude\/aixle-project-id/);
    expect(screen.getByLabelText("chmod command")).toHaveTextContent(
      "chmod +x ~/.aixle/otel-headers.sh",
    );

    await userEvent.click(screen.getByRole("tab", { name: "Windows" }));

    const windowsSteps = Array.from(
      screen.getByRole("tabpanel", { name: "Windows" }).querySelectorAll("p.font-medium"),
    ).map((el) => el.textContent);
    expect(windowsSteps).toHaveLength(3);
    expect(windowsSteps[2]).toMatch(/^3\. \.claude\/aixle-project-id/);
    expect(screen.queryByLabelText("chmod command")).toBeNull();
  });

  it("puts the token and helper in the user-level settings of the 2.1.282+ setup, with no user id", async () => {
    renderDialog();
    await createToken();
    const unix = JSON.parse(
      screen.getByLabelText("~/.claude/settings.json contents (macOS / Linux)").textContent ?? "{}",
    );
    await userEvent.click(screen.getByRole("tab", { name: "Windows" }));
    const windows = JSON.parse(
      screen.getByLabelText("~/.claude/settings.json contents (Windows)").textContent ?? "{}",
    );

    for (const settings of [unix, windows]) {
      expect(settings.env.CLAUDE_CODE_ENABLE_TELEMETRY).toBe("1");
      expect(settings.env.OTEL_EXPORTER_OTLP_PROTOCOL).toBe("http/json");
      expect(settings.env.OTEL_EXPORTER_OTLP_ENDPOINT).toMatch(/:4318$|:4318\//);
      expect(settings.env.OTEL_EXPORTER_OTLP_HEADERS).toBe(
        `Authorization=Bearer ${TOKEN}`,
      );
      expect(settings.env.OTEL_EXPORTER_OTLP_HEADERS).not.toContain("X-Aixle-Insights-Project-Id");
      expect(settings.env.OTEL_RESOURCE_ATTRIBUTES).toBeUndefined();
    }
    expect(unix.otelHeadersHelper).toMatch(/otel-headers\.sh$/);
    expect(windows.otelHeadersHelper).toContain("-ExecutionPolicy Bypass");
    expect(windows.otelHeadersHelper).toMatch(/otel-headers\.ps1$/);
  });

  it("ships native helper scripts that keep telemetry off without the project marker", async () => {
    renderDialog({ token: TOKEN, userId: USER_ID });
    const sh = screen.getByLabelText("otel-headers.sh contents").textContent ?? "";
    await userEvent.click(screen.getByRole("tab", { name: "Windows" }));
    const ps1 = screen.getByLabelText("otel-headers.ps1 contents").textContent ?? "";

    for (const script of [sh, ps1]) {
      expect(script).toContain(".claude/aixle-project-id");
      expect(script).toContain("X-Aixle-Insights-Project-Id");
      expect(script).toContain("exit 1");
      expect(script).not.toContain(TOKEN);
      expect(script).not.toContain(USER_ID);
      expect(script).not.toMatch(/\bnode\b/i);
    }
    expect(sh.startsWith("#!/bin/bash")).toBe(true);
    expect(sh).toContain("printf '{\"X-Aixle-Insights-Project-Id\":\"%s\"}\\n'");
  });

  it("maps the project through a marker file instead of any project settings", () => {
    renderDialog({ token: TOKEN, userId: USER_ID });

    expect(screen.getByLabelText(".claude/aixle-project-id contents")).toHaveTextContent(
      "<YOUR_PROJECT_ID>",
    );
    expect(screen.queryByLabelText(".claude/settings.json contents")).toBeNull();
    expect(screen.queryByLabelText("Project .claude/settings.json contents")).toBeNull();
  });

  it("carries the project id in the headers so Desktop attributes it, and no user id", async () => {
    await openLegacyClaudeCode();

    const local = screen.getByLabelText(".claude/settings.local.json contents").textContent ?? "";
    const env = screen.getByLabelText("Claude Code OTLP environment variables").textContent ?? "";

    for (const snippet of [local, env]) {
      expect(snippet).not.toContain("User-Id");
      expect(snippet).toContain("X-Aixle-Insights-Project-Id=");
    }
  });

  it("declares the project as a shared resource attribute, without the personal user id", async () => {
    await openLegacyClaudeCode({ token: TOKEN });

    const shared = JSON.parse(
      screen.getByLabelText(".claude/settings.json contents").textContent ?? "{}",
    );

    expect(shared.env.OTEL_RESOURCE_ATTRIBUTES).toBe("project_id=<YOUR_PROJECT_ID>");
    expect(shared.env.OTEL_RESOURCE_ATTRIBUTES).not.toContain("user_id");
  });

  it("keeps the credential out of the committed settings file", async () => {
    await openLegacyClaudeCode({ token: TOKEN });

    const shared = screen.getByLabelText(".claude/settings.json contents").textContent ?? "";
    const local = screen.getByLabelText(".claude/settings.local.json contents").textContent ?? "";

    expect(shared).not.toContain(TOKEN);
    expect(shared).not.toContain("OTEL_EXPORTER_OTLP_HEADERS");

    expect(local).toContain(TOKEN);
  });

  it("puts nothing but the headers in the local file", async () => {
    await openLegacyClaudeCode({ token: TOKEN });

    const local = JSON.parse(
      screen.getByLabelText(".claude/settings.local.json contents").textContent ?? "{}",
    );

    expect(Object.keys(local)).toEqual(["env"]);
    expect(Object.keys(local.env)).toEqual(["OTEL_EXPORTER_OTLP_HEADERS"]);
  });

  it("keeps the rest of the telemetry config in the shared file", async () => {
    await openLegacyClaudeCode({ token: TOKEN });

    const shared = JSON.parse(
      screen.getByLabelText(".claude/settings.json contents").textContent ?? "{}",
    );

    expect(shared.env).toMatchObject({
      CLAUDE_CODE_ENABLE_TELEMETRY: "1",
      OTEL_LOGS_EXPORTER: "otlp",
      OTEL_RESOURCE_ATTRIBUTES: "project_id=<YOUR_PROJECT_ID>",
    });
  });

  it("uses a real token in the snippet when one was just minted", async () => {
    await openLegacyClaudeCode({ token: TOKEN });

    const snippet = screen.getByLabelText(".claude/settings.local.json contents").textContent ?? "";
    expect(snippet).toContain(`Authorization=Bearer ${TOKEN}`);
    expect(snippet).not.toContain("<YOUR_PERSONAL_OTEL_TOKEN>");
  });

  it("offers to create the token first, and shows it once after creating", async () => {
    renderDialog();

    expect(screen.getByText("Your personal OTEL token")).toBeInTheDocument();
    expect(screen.queryByLabelText("Personal OTEL token")).not.toBeInTheDocument();

    await createToken();

    expect(screen.getByLabelText("Personal OTEL token")).toHaveTextContent(PERSONAL_TOKEN);
    expect(screen.getByText(/shown only once/i)).toBeInTheDocument();
    expect(screen.queryByText(/previous token stopped working/i)).not.toBeInTheDocument();
    expect(hooks.create).toHaveBeenCalledWith({ orgId: "org-1", toolName: "otel" });
  });

  it("shows no user id anywhere in the dialog", async () => {
    renderDialog();
    await createToken();

    expect(screen.queryByLabelText("User ID")).not.toBeInTheDocument();
    expect(document.body.textContent).not.toContain("X-Aixle-Insights-User-Id");
    expect(document.body.textContent).not.toContain("<YOUR_USER_ID>");
  });

  it("drops the token when the dialog closes: re-opening shows Token created, never the old value", async () => {
    const { rerender } = render(
      <MemoryRouter>
        <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" />
      </MemoryRouter>,
    );
    await createToken();
    expect(screen.getByLabelText("Personal OTEL token")).toBeInTheDocument();

    // Closing goes through Escape so the dialog's own close handler runs.
    await userEvent.keyboard("{Escape}");
    hooks.accounts = {
      data: [{ id: "acc-1", toolName: "otel", connectionState: "waiting_for_connection" }],
      isLoading: false,
      isError: false,
    };
    rerender(
      <MemoryRouter>
        <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" />
      </MemoryRouter>,
    );

    expect(screen.getByText("Token created.")).toBeInTheDocument();
    expect(screen.getByText("Waiting for first event")).toBeInTheDocument();
    expect(screen.queryByText(PERSONAL_TOKEN)).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Generate a new token" })).toBeInTheDocument();
  });

  it("regenerates after a confirm that says the old token stops at once, and shows the new one", async () => {
    hooks.accounts = {
      data: [{ id: "acc-1", toolName: "otel", connectionState: "active" }],
      isLoading: false,
      isError: false,
    };
    hooks.regenerate.mockResolvedValue({ data: { ingestToken: PERSONAL_TOKEN } });
    renderDialog();

    expect(screen.getByText("Receiving events")).toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: "Generate a new token" }));
    expect(screen.getByText(/current token stops working immediately/i)).toBeInTheDocument();
    expect(hooks.regenerate).not.toHaveBeenCalled();

    await userEvent.click(screen.getByRole("button", { name: "Generate new token" }));

    expect(await screen.findByText("Your new personal OTEL token")).toBeInTheDocument();
    expect(screen.getByLabelText("Personal OTEL token")).toHaveTextContent(PERSONAL_TOKEN);
    expect(screen.getByText(/previous token stopped working/i)).toBeInTheDocument();
    expect(hooks.regenerate).toHaveBeenCalledWith({ orgId: "org-1", accountId: "acc-1" });
  });

  it("shows an error and no token when create fails", async () => {
    hooks.create.mockRejectedValue(new Error("boom"));
    renderDialog();

    await userEvent.click(screen.getByRole("button", { name: "Create my token" }));

    expect(await screen.findByText("Couldn't create your token. Try again.")).toBeInTheDocument();
    expect(screen.queryByLabelText("Personal OTEL token")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Create my token" })).toBeInTheDocument();
  });

  it("shows an error and no token when regenerate fails, keeping the token-created state", async () => {
    hooks.accounts = {
      data: [{ id: "acc-1", toolName: "otel", connectionState: "active" }],
      isLoading: false,
      isError: false,
    };
    hooks.regenerate.mockRejectedValue(new Error("boom"));
    renderDialog();

    await userEvent.click(screen.getByRole("button", { name: "Generate a new token" }));
    await userEvent.click(screen.getByRole("button", { name: "Generate new token" }));

    expect(await screen.findByText("Couldn't generate a new token. Try again.")).toBeInTheDocument();
    expect(screen.queryByLabelText("Personal OTEL token")).not.toBeInTheDocument();
    expect(screen.getByText("Token created.")).toBeInTheDocument();
  });

  it("shows a skeleton while the token status loads and an error when the lookup fails", () => {
    hooks.accounts = { data: [], isLoading: true, isError: false };
    const { unmount } = renderDialog();
    expect(screen.getByTestId("otel-token-loading")).toBeInTheDocument();
    unmount();

    hooks.accounts = { data: [], isLoading: false, isError: true };
    renderDialog();
    expect(screen.getByText("Couldn't load your token status. Close and try again.")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Create my token" })).not.toBeInTheDocument();
  });

  it("tells members to re-run the installer (transition banner)", () => {
    renderDialog();

    expect(screen.getByText(/re-run the installer to switch to your personal token/i)).toBeInTheDocument();
  });

  it("gives a viewer no token action and no snippets, just the explanation", () => {
    renderDialog({ isViewer: true });

    expect(screen.getByText(/viewers can't send telemetry/i)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Create my token" })).not.toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: "Codex" })).not.toBeInTheDocument();
  });

  it("offers a Custom tab after the tool tabs", () => {
    renderDialog();

    const [toolTabs] = screen.getAllByRole("tablist");
    const tabs = within(toolTabs).getAllByRole("tab").map((tab) => tab.textContent);
    expect(tabs).toEqual(["Claude Code", "Cursor", "Codex", "Gemini CLI", "Kiro", "Custom"]);
  });

  it("shows a runnable curl for the Custom tab, with the personal token and a valid OTLP body", async () => {
    await openTab("Custom", { token: TOKEN });

    const curl = screen.getByLabelText("Custom curl example").textContent ?? "";

    expect(curl).toMatch(/^curl -sS -X POST "https?:\/\/[^"]+:4318\/v1\/logs" \\\n/);
    expect(curl).toContain(`-H "Authorization: Bearer ${TOKEN}"`);
    expect(curl).not.toContain("User-Id");
    expect(curl).toContain('-H "X-Aixle-Insights-Project-Id: <YOUR_PROJECT_ID>"');

    const body = JSON.parse(curl.slice(curl.indexOf("-d '") + 4, curl.lastIndexOf("'")));
    const resource = body.resourceLogs[0].resource.attributes;
    const record = body.resourceLogs[0].scopeLogs[0].logRecords[0];
    const keys = record.attributes.map((attribute: { key: string }) => attribute.key);

    expect(resource).toEqual([{ key: "service.name", value: { stringValue: "my-tool" } }]);
    expect(keys).toEqual(
      expect.arrayContaining([
        "gen_ai.request.model",
        "gen_ai.usage.input_tokens",
        "gen_ai.usage.output_tokens",
      ]),
    );
    expect(record.timeUnixNano).toBeUndefined();
  });

  it("keeps the Custom example from being mistaken for a known tool", async () => {
    await openTab("Custom", { token: TOKEN });

    const curl = screen.getByLabelText("Custom curl example").textContent ?? "";

    for (const known of ["claude-code", "claude_code", "cursor", "codex", "gemini-cli", "kiro"]) {
      expect(curl).not.toContain(`"${known}"`);
    }
    expect(curl).not.toMatch(/"(?:claude_code|codex|cursor|gemini_cli|kiro)[._]/);
  });

  it("falls back to a placeholder in the Custom curl when no token is created yet", async () => {
    await openTab("Custom");

    const curl = screen.getByLabelText("Custom curl example").textContent ?? "";
    expect(curl).toContain("Bearer <YOUR_PERSONAL_OTEL_TOKEN>");
    expect(curl).not.toContain("User-Id");
  });

  describe("git remote header (US 35 / A19)", () => {
    const HEADER = "X-Aixle-Insights-Git-Remote";

    it("has both Claude Code helper scripts send the remote next to the project id", async () => {
      renderDialog({ token: TOKEN, userId: USER_ID });
      const sh = screen.getByLabelText("otel-headers.sh contents").textContent ?? "";
      await userEvent.click(screen.getByRole("tab", { name: "Windows" }));
      const ps1 = screen.getByLabelText("otel-headers.ps1 contents").textContent ?? "";

      for (const script of [sh, ps1]) {
        expect(script).toContain(HEADER);
        expect(script).toContain("remote get-url origin");
      }
      expect(sh).toContain("printf '{\"X-Aixle-Insights-Project-Id\":\"%s\"}\\n'");
    });

    it("sends the remote on the Codex tab", async () => {
      await openTab("Codex");
      const snippet = screen.getByLabelText("~/.codex/aixle.config.toml contents").textContent ?? "";
      expect(snippet).toContain(`"${HEADER}"`);
    });

    it("sends the remote on the Gemini CLI tab", async () => {
      await openTab("Gemini CLI");
      const snippet = screen.getByLabelText(".gemini/.env contents").textContent ?? "";
      expect(snippet).toContain(`${HEADER}=`);
    });

    it("sends the remote from the Cursor hook, credentials stripped", async () => {
      await openTab("Cursor");
      const hook = screen.getByLabelText("cursor-otel-hook.py contents").textContent ?? "";
      expect(hook).toContain(`headers["${HEADER}"] = git_remote`);
      expect(hook).toContain("strip_remote_credentials");
    });
  });

  it("lists the Cursor chmod command as its own step after adding both scripts", async () => {
    await openTab("Cursor");

    const steps = screen
      .getAllByText(/^\d\. /, { selector: "p.font-medium" })
      .map((el) => el.textContent);

    expect(steps[0]).toMatch(/^1\. Add .*cursor-otel-hook\.py$/);
    expect(steps[1]).toMatch(/^2\. Add .*run-otel-hook\.sh$/);
    expect(steps[2]).toBe("3. Make both scripts executable");
    expect(steps[3]).toMatch(/^4\. Create .*\.env\.hooks$/);
    expect(steps[4]).toBe("5. Register the hooks");
    expect(screen.getByLabelText("Cursor chmod command")).toHaveTextContent(
      "chmod +x .cursor/scripts/run-otel-hook.sh .cursor/scripts/cursor-otel-hook.py",
    );
  });

  it("lets the Cursor hook take the project id from the env before looking it up", async () => {
    await openTab("Cursor", { userId: USER_ID });

    const env = screen.getByLabelText(".cursor/.env.hooks contents").textContent ?? "";
    expect(env).toContain("AIXLE_INSIGHTS_PROJECT_ID=");

    const hook = screen.getByLabelText("cursor-otel-hook.py contents").textContent ?? "";
    expect(hook).toContain('os.environ.get("AIXLE_INSIGHTS_PROJECT_ID"');
  });
});

describe("OtelSetupInstructionsDialog — setup values (AIX-838)", () => {
  it("shows no endpoint or authorization header rows", () => {
    renderDialog({ token: "tok_123" });
    expect(screen.queryByLabelText("Collector endpoint (gRPC)")).toBeNull();
    expect(screen.queryByLabelText("Authorization header")).toBeNull();
  });

  it("shows the ID of the selected project and lets the user copy it", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter>
        <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" />
      </MemoryRouter>,
    );

    expect(screen.queryByLabelText("Project ID")).toBeNull();
    await user.click(screen.getByRole("combobox", { name: "Project" }));
    await user.click(await screen.findByRole("option", { name: "Beta" }));

    expect(screen.getByLabelText("Project ID").textContent).toBe("proj-2");
    await user.click(screen.getByRole("button", { name: "Copy Project ID" }));
    expect(await navigator.clipboard.readText()).toBe("proj-2");
  });

  it("substitutes the selected project id into the setup snippets", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter>
        <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" token="tok_123" userId="user-1" />
      </MemoryRouter>,
    );

    // Default marker file carries the placeholder until a project is chosen.
    expect(screen.getByLabelText(".claude/aixle-project-id contents").textContent).toBe(
      "<YOUR_PROJECT_ID>",
    );

    await user.click(screen.getByRole("combobox", { name: "Project" }));
    await user.click(await screen.findByRole("option", { name: "Beta" }));

    // Claude Code marker file now holds the real id, no placeholder left.
    const marker = screen.getByLabelText(".claude/aixle-project-id contents").textContent ?? "";
    expect(marker).toBe("proj-2");
    expect(marker).not.toContain("<YOUR_PROJECT_ID>");

    // The Codex header is filled in too.
    await user.click(screen.getByRole("tab", { name: "Codex" }));
    const codex = screen.getByLabelText("~/.codex/aixle.config.toml contents").textContent ?? "";
    expect(codex).toContain('"X-Aixle-Insights-Project-Id" = "proj-2"');
    expect(codex).not.toContain("<YOUR_PROJECT_ID>");
  });
});

describe("OtelSetupInstructionsDialog — Claude Code client switch (AIX-845)", () => {
  it("offers Claude Desktop and Claude CLI under 2.1.282+, Desktop selected", () => {
    renderDialog();

    expect(screen.getByRole("tab", { name: "Claude Desktop" })).toHaveAttribute("aria-selected", "true");
    expect(screen.getByRole("tab", { name: "Claude CLI" })).toHaveAttribute("aria-selected", "false");
    expect(screen.getByLabelText("otel-headers.sh contents")).toBeInTheDocument();
    expect(screen.getByText(/bundled Claude Code, not the app version/)).toBeInTheDocument();
  });

  it("gives the CLI a script-free setup run with claude --settings", async () => {
    renderDialog();
    await createToken();
    await userEvent.click(screen.getByRole("tab", { name: "Claude CLI" }));

    expect(screen.queryByLabelText("otel-headers.sh contents")).toBeNull();
    expect(screen.queryByRole("button", { name: /cat command/i })).toBeNull();
    expect(screen.queryByText(/bundled Claude Code, not the app version/)).toBeNull();
    expect(screen.getByText("claude --version")).toBeInTheDocument();
    expect(screen.getByLabelText("Claude CLI settings flag (macOS / Linux)").textContent).toBe(
      "claude --settings .claude/otel.json",
    );

    const settings = JSON.parse(screen.getByLabelText(".claude/otel.json contents").textContent ?? "");
    expect(settings.otelHeadersHelper).toBeUndefined();
    expect(settings.env.OTEL_EXPORTER_OTLP_HEADERS).toBe(
      `Authorization=Bearer ${PERSONAL_TOKEN},X-Aixle-Insights-Project-Id=<YOUR_PROJECT_ID>,X-Aixle-Insights-Git-Remote=<YOUR_GIT_REMOTE>`,
    );
  });

  it("splits the CLI run command into Windows and macOS/Linux variants", async () => {
    renderDialog();
    await userEvent.click(screen.getByRole("tab", { name: "Claude CLI" }));

    expect(screen.getByRole("tab", { name: "macOS / Linux" })).toBeInTheDocument();
    await userEvent.click(screen.getByRole("tab", { name: "Windows" }));
    expect(screen.getByLabelText("Claude CLI settings flag (Windows)").textContent).toBe(
      "claude --settings .claude\\otel.json",
    );
  });

  it("keeps the legacy tab free of the client switch", async () => {
    renderDialog();
    await userEvent.click(screen.getByRole("tab", { name: "older than 2.1.282" }));

    expect(screen.queryByRole("tab", { name: "Claude CLI" })).toBeNull();
  });
});

describe("OtelSetupInstructionsDialog — install command (AIX-846)", () => {
  const USER = "22222222-2222-4222-8222-222222222222";
  const TOKEN = PERSONAL_TOKEN;

  const command = () => screen.getByLabelText("Install command").textContent ?? "";

  it("offers a copy button for a one-line curl | sh command", () => {
    renderDialog({ userId: USER });

    expect(screen.getByRole("button", { name: "Copy install command" })).toBeInTheDocument();
    expect(command()).toMatch(/^curl -fsSL \S+\/install\.sh \| sh -s -- /);
  });

  it("is a menu command: no tool or mode, the reader picks in the terminal", async () => {
    renderDialog({ userId: USER });
    const before = command();

    await userEvent.click(screen.getByRole("tab", { name: "Codex" }));

    expect(command()).toBe(before);
    expect(command()).not.toContain("--tool");
    expect(command()).not.toContain("--mode");
  });

  it("never carries the token, even when one was just minted", () => {
    renderDialog({ userId: USER, token: TOKEN });

    expect(command()).not.toContain(TOKEN);
    expect(command()).not.toContain("aixle_otel_");
  });

  it("adds the selected project, and says the installer will ask for it otherwise", async () => {
    render(
      <MemoryRouter>
        <OtelSetupInstructionsDialog open onOpenChange={() => {}} orgId="org-1" userId={USER} />
      </MemoryRouter>,
    );
    expect(command()).not.toContain("--project-id");
    expect(screen.getByText(/installer will ask for the project id/i)).toBeInTheDocument();

    await userEvent.click(screen.getByRole("combobox", { name: "Project" }));
    await userEvent.click(await screen.findByRole("option", { name: "Beta" }));

    expect(command()).toContain("--project-id proj-2");
    expect(screen.queryByText(/installer will ask for the project id/i)).not.toBeInTheDocument();
  });

  it("has no per-tool variant of the command", () => {
    renderDialog({ userId: USER });

    expect(screen.queryByText(/skip the menu/i)).not.toBeInTheDocument();
    expect(screen.queryByRole("combobox", { name: "Claude Code install mode" })).not.toBeInTheDocument();
  });
});

describe("OtelSetupInstructionsDialog — project-level entry point (AIX-854)", () => {
  const PROJECT = "99999999-8888-7777-6666-555555555555";

  it("locks to the injected project id and suppresses the org project picker", () => {
    renderDialog({ projectId: PROJECT });

    // No org dropdown at project level — the project is already fixed.
    expect(screen.queryByRole("combobox", { name: "Project" })).toBeNull();
    // The project id is shown directly as a copyable value.
    expect(screen.getByLabelText("Project ID").textContent).toBe(PROJECT);
  });

  it("substitutes the injected project id into the snippets without any selection", async () => {
    renderDialog({ projectId: PROJECT });

    const marker = screen.getByLabelText(".claude/aixle-project-id contents").textContent ?? "";
    expect(marker).toBe(PROJECT);
    expect(marker).not.toContain("<YOUR_PROJECT_ID>");

    await userEvent.click(screen.getByRole("tab", { name: "Custom" }));
    const curl = screen.getByLabelText("Custom curl example").textContent ?? "";
    expect(curl).toContain(`X-Aixle-Insights-Project-Id: ${PROJECT}`);
    expect(curl).not.toContain("User-Id");
  });

  it("feeds the injected project id into the install command", () => {
    renderDialog({ projectId: PROJECT });

    const command = screen.getByLabelText("Install command").textContent ?? "";
    expect(command).toContain(`--project-id ${PROJECT}`);
    expect(screen.queryByText(/installer will ask for the project id/i)).not.toBeInTheDocument();
  });
});

describe("OtelSetupInstructionsDialog — Kiro tab (AIX-871)", () => {
  const TOKEN = PERSONAL_TOKEN;

  async function openKiroTab(props: { projectId?: string } = {}) {
    renderDialog(props);
    await userEvent.click(screen.getByRole("tab", { name: "Kiro" }));
  }

  it("lists the steps in order", async () => {
    await openKiroTab();

    const steps = screen
      .getAllByText(/^\d\. /, { selector: "p.font-medium" })
      .map((el) => el.textContent);

    expect(steps[0]).toMatch(/^1\. Add .*kiro-otel-hook\.py$/);
    expect(steps[1]).toMatch(/^2\. Add .*run-otel-hook\.sh$/);
    expect(steps[2]).toBe("3. Make both scripts executable");
    expect(steps[3]).toMatch(/^4\. Create .*\.env\.hooks$/);
    expect(steps[4]).toBe("5. Register the hooks");
    expect(steps[5]).toBe("6. Start Kiro");
    expect(screen.getByLabelText("Kiro chmod command")).toHaveTextContent(
      "chmod +x .kiro/scripts/run-otel-hook.sh .kiro/scripts/kiro-otel-hook.py",
    );
    expect(screen.getByLabelText("Kiro V3 run command")).toHaveTextContent("kiro-cli --v3");

    await userEvent.click(screen.getByRole("tab", { name: "Kiro 2.x" }));
    expect(screen.getByLabelText("Kiro run command")).toHaveTextContent("kiro-cli chat --agent aixle-insights");
  });

  it("fills the token, and no user id, into .kiro/.env.hooks and the hook script", async () => {
    renderDialog();
    await createToken();
    await userEvent.click(screen.getByRole("tab", { name: "Kiro" }));

    const env = screen.getByLabelText(".kiro/.env.hooks contents").textContent ?? "";
    expect(env).toContain(`AIXLE_INSIGHTS_OTLP_TOKEN=${TOKEN}`);
    expect(env).not.toContain("USER_ID");
    const hook = screen.getByLabelText("kiro-otel-hook.py contents").textContent ?? "";
    expect(hook).not.toContain("User-Id");
    expect(env).toContain("AIXLE_INSIGHTS_OTEL_COLLECTOR_URL=");
  });

  it("registers the prompt and stop hooks on the aixle-insights agent", async () => {
    await openKiroTab();
    await userEvent.click(screen.getByRole("tab", { name: "Kiro 2.x" }));

    const agent = JSON.parse(screen.getByLabelText("Kiro agent aixle-insights.json contents").textContent ?? "");
    expect(agent.name).toBe("aixle-insights");
    expect(Object.keys(agent.hooks).sort()).toEqual(["stop", "userPromptSubmit"]);
  });

  it("registers the prompt and stop hooks for Kiro V3 as a workspace hooks file", async () => {
    await openKiroTab();

    const file = JSON.parse(screen.getByLabelText("Kiro V3 hooks aixle-insights.json contents").textContent ?? "");
    expect(file.version).toBe("v1");
    expect(file.hooks.map((h: { trigger: string }) => h.trigger)).toEqual(["UserPromptSubmit", "Stop"]);
  });

  it("shows the same hook script that install.sh embeds", async () => {
    await openKiroTab();

    const shown = screen.getByLabelText("kiro-otel-hook.py contents").textContent ?? "";
    const installer = readFileSync(resolve(process.cwd(), "public/install.sh"), "utf8");
    const embedded = /<<'AIXLE_KIRO_HOOK_PY'\n([\s\S]*?)\nAIXLE_KIRO_HOOK_PY\n/.exec(installer)?.[1];
    expect(shown).toBe(`${embedded}\n`);
  });

  // The repo root is not mounted in the web container; install.test.sh covers it there.
  const repoCopy = resolve(process.cwd(), "../../.kiro/scripts/kiro-otel-hook.py");
  it.skipIf(!existsSync(repoCopy))("shows the same hook script that ships in .kiro/scripts", async () => {
    await openKiroTab();

    const shown = screen.getByLabelText("kiro-otel-hook.py contents").textContent ?? "";
    expect(shown).toBe(readFileSync(repoCopy, "utf8"));
  });
});

describe("OtelSetupInstructionsDialog — narrow screens (FLOW-222)", () => {
  it("lets the dialog content and the tab list shrink instead of scrolling sideways", () => {
    renderDialog();

    const content = screen.getByRole("dialog");
    expect(content.className).toContain("overflow-x-hidden");
    expect(content.className).toContain("[&>*]:min-w-0");
    const tabList = screen.getByRole("tab", { name: "Claude Code" }).closest('[role="tablist"]');
    expect(tabList?.className).toContain("flex-wrap");
  });
});
