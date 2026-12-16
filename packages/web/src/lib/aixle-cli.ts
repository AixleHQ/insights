import {
  resolveAixleIngestHost,
  resolveAixleKeycloakIssuer,
  resolveInstallScriptUrl,
  resolveOtelCollectorUrl,
} from "@/lib/ingest-host";

/**
 * The two npm release channels for `@aixle/insights` (AIX-614).
 *
 * - `stable`  — plain `X.Y.Z`, published to the `latest` dist-tag. What everyone runs.
 * - `staging` — `X.Y.Z-staging`, published to the `staging` dist-tag. QA only; a plain
 *               `npm install` never resolves to it, because no ordinary semver range
 *               matches a prerelease.
 */
export type AixleChannel = "stable" | "staging";

/**
 * A channel is a *target*, not just a package name: it pairs the npm spec with the
 * backend that build should talk to.
 *
 * IMPORTANT — both channels currently resolve to the SAME host, deliberately.
 * Production is not live yet, so stable and staging builds are both pointed at the
 * environment serving this sheet and differ only by npm package. Once production
 * launches, `stable` moves to the production host while `staging` stays on QA, and at
 * that point `host` / `keycloakUrl` will differ per channel.
 *
 * Do not "simplify" this by hoisting the shared host back into a single variable — the
 * duplication is what makes that future change a config edit rather than a refactor of
 * the component. `IngestTokenConnectSheet.test.tsx` asserts the two hosts are currently
 * equal, so it fails loudly at launch, which is exactly when the production target
 * needs filling in.
 */
export interface AixleChannelTarget {
  /** npm spec passed to `npx -y <spec> init` */
  packageSpec: string;
  /** value for `--host` */
  host: string;
  /** value for `--keycloak-url` */
  keycloakUrl: string;
}

export function resolveAixleChannelTarget(channel: AixleChannel): AixleChannelTarget {
  const host = resolveAixleIngestHost();
  const keycloakUrl = resolveAixleKeycloakIssuer();

  switch (channel) {
    case "staging":
      return { packageSpec: "@aixle/insights@staging", host, keycloakUrl };
    case "stable":
    default:
      // TODO(production launch): point this at the production host + realm.
      return { packageSpec: "@aixle/insights", host, keycloakUrl };
  }
}

/**
 * Which channel to preselect. The sheet is served by a specific environment, and the
 * build you want is the one matching it — QA on staging wants the staging build.
 *
 * Correct today (staging → staging) and still correct after the production split, so it
 * needs no revisiting.
 */
export function defaultAixleChannel(): AixleChannel {
  return /(^|\.)staging\./.test(window.location.hostname) ? "staging" : "stable";
}

/**
 * Resolved channel for the current page load.
 *
 * QA override: append ?channel=staging (or ?channel=stable) to any page URL to pin
 * the channel regardless of hostname. This replaces the visible radio selector
 * removed in AIX-634.
 */
export function resolvedAixleChannel(): AixleChannel {
  const override = new URLSearchParams(window.location.search).get("channel");
  if (override === "staging" || override === "stable") return override;
  return defaultAixleChannel();
}

/** Tools the npm CLI can device-login (`init --tool-name`). */
export type AixleInitTool = "claude_code" | "cursor";

/** `npx -y @aixle/insights init` with the flags required for MCP device-flow setup. */
export function buildAixleInsightsInitCommand(
  organizationId: string,
  channel: AixleChannel = resolvedAixleChannel(),
  toolName?: AixleInitTool,
): string {
  const { packageSpec, host, keycloakUrl } = resolveAixleChannelTarget(channel);
  const toolFlag = toolName ? ` --tool-name ${toolName}` : "";
  return `npx -y ${packageSpec} init${toolFlag} --host ${host} --keycloak-url ${keycloakUrl} --organization-id ${organizationId}`;
}

/** `--tool` values understood by `install.sh`. */
export type AixleInstallTool = "codex" | "gemini-cli" | "kiro";

/**
 * One-line `install.sh` installer. Carries only ids and the collector host: the installer asks for
 * your personal token on the terminal, so the token never lands in shell history or in this
 * command. `--tool` is omitted when `tool` is not given (the installer then shows a menu).
 */
export function buildAixleInstallCommand({
  tool,
  projectId,
}: {
  tool?: AixleInstallTool;
  projectId?: string;
}): string {
  const args: string[] = [];
  if (tool) args.push(`--tool ${tool}`);
  args.push(`--host ${resolveOtelCollectorUrl("http")}`);
  if (projectId) args.push(`--project-id ${projectId}`);
  return `curl -fsSL ${resolveInstallScriptUrl()} | sh -s -- ${args.join(" ")}`;
}
