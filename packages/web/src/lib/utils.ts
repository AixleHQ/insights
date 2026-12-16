import { clsx, type ClassValue } from "clsx"
import { twMerge } from "tailwind-merge"
import type { ToolEvent } from "@/lib/types";

export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs))
}

/**
 * Format a Date as a local YYYY-MM-DD string (not toISOString, which renders
 * in UTC and can shift the calendar day for users outside UTC).
 */
export function formatLocalDate(d: Date): string {
  const year = d.getFullYear();
  const month = String(d.getMonth() + 1).padStart(2, "0");
  const day = String(d.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

/**
 * Format a date string as relative time (e.g., "5m ago", "2h ago")
 */
export function formatDistanceToNow(date: string | Date | undefined | null): string {
  if (!date) return "unknown";

  const now = new Date();
  const target = typeof date === "string" ? new Date(date) : date;

  // Check for invalid date
  if (isNaN(target.getTime())) return "unknown";

  const diffMs = now.getTime() - target.getTime();
  const diffSec = Math.floor(diffMs / 1000);
  const diffMin = Math.floor(diffSec / 60);
  const diffHour = Math.floor(diffMin / 60);
  const diffDay = Math.floor(diffHour / 24);

  if (diffSec < 60) return "just now";
  if (diffMin < 60) return `${diffMin}m ago`;
  if (diffHour < 24) return `${diffHour}h ago`;
  if (diffDay < 14) return `${diffDay}d ago`;
  if (diffDay < 30) return `${Math.floor(diffDay / 7)}w ago`;

  const dateOpts: Intl.DateTimeFormatOptions = { month: "short", day: "numeric" };
  if (target.getFullYear() !== now.getFullYear()) {
    dateOpts.year = "numeric";
  }
  return target.toLocaleDateString("en-US", dateOpts);
}

/**
 * Derive a repository name and full_name from a git remote URL. Supports both
 * https (`https://host/org/repo.git`) and scp-like ssh (`git@host:org/repo.git`)
 * forms. `fullName` is "org/repo"; `name` is the last path segment.
 * Returns null when no repo segment can be parsed.
 */
export function parseGitRemoteUrl(remote: string): { name: string; fullName: string } | null {
  const trimmed = remote.trim().replace(/\.git$/i, "").replace(/\/+$/, "");
  if (!trimmed) return null;

  // Strip protocol/host: everything after the host becomes the path.
  let path = trimmed;
  const scpMatch = trimmed.match(/^[^@/]+@[^:]+:(.+)$/); // git@host:org/repo
  if (scpMatch) {
    path = scpMatch[1];
  } else {
    const withoutScheme = trimmed.replace(/^[a-z][a-z0-9+.-]*:\/\//i, "");
    const firstSlash = withoutScheme.indexOf("/");
    if (firstSlash === -1) return null;
    path = withoutScheme.slice(firstSlash + 1);
  }

  const segments = path.split("/").filter(Boolean);
  if (segments.length === 0) return null;

  const name = segments[segments.length - 1];
  const fullName = segments.slice(-2).join("/");
  return { name, fullName };
}

/**
 * Format a number as currency
 */
export function formatCurrency(value: number): string {
  return new Intl.NumberFormat("en-US", {
    style: "currency",
    currency: "USD",
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(value);
}

/**
 * Format a number with thousand separators
 */
export function formatNumber(value: number): string {
  return new Intl.NumberFormat("en-US").format(value);
}

/**
 * Known tool name mappings for proper display
 */
const TOOL_NAME_MAP: Record<string, string> = {
  "claude_code": "Claude Code",
  "claude-code": "Claude Code",
  "github_copilot": "GitHub Copilot",
  "github-copilot": "GitHub Copilot",
  "github": "GitHub",
  "gitlab": "GitLab",
  "bitbucket": "Bitbucket",
  "cursor": "Cursor",
  "aider": "Aider",
  "codeium": "Codeium",
  "windsurf": "Windsurf",
  "continue": "Continue",
  "copilot": "Copilot",
  "tabnine": "Tabnine",
  "cody": "Cody",
  "supermaven": "Supermaven",
  "sourcegraph": "Sourcegraph",
  "replit": "Replit",
  "amazon_q": "Amazon Q",
  "amazon-q": "Amazon Q",
  "gemini": "Gemini",
  "chatgpt": "ChatGPT",
  "openai": "OpenAI",
  "openai_api": "OpenAI API",
  "openrouter_api": "OpenRouter API",
  "gemini_api": "Gemini API",
  "bedrock_api": "Amazon Bedrock",
  "codex": "Codex",
  "gemini_cli": "Gemini CLI",
  "gemini-cli": "Gemini CLI",
  "kiro": "Kiro",
  "grok": "Grok",
  "antigravity": "Antigravity",
  "copilot_cli": "Copilot CLI",
  "anthropic": "Anthropic",
  "anthropic_api": "Anthropic API",
  "jira": "Jira",
  "linear": "Linear",
  "custom": "Custom",
  // Provider / source for Aixle Flow rows (billing `by_provider`, provider filter).
  "aixle_flow": "Aixle Flow",
};

/**
 * Whether `slug` has an explicit curated label in `TOOL_NAME_MAP` (vs. the
 * Title-case fallback). Testable surface for the label-drift guard: single-word
 * slugs like `custom` humanize identically with or without a map entry, so map
 * membership must be checked directly.
 */
export function hasCuratedToolLabel(slug: string): boolean {
  return Object.prototype.hasOwnProperty.call(TOOL_NAME_MAP, slug.toLowerCase().trim());
}

/**
 * Map a ToolEvent API response to the EventRow shape expected by EventsTable.
 */
export function toEventRow(e: ToolEvent) {
  return {
    id: e.id,
    tool_name: e.toolName,
    event_type: e.eventType,
    attribution: e.attribution,
    risk_level: e.riskLevel,
    cost_usd: e.costUsd,
    cost_basis: e.costBasis,
    // Both counts unknown (NULL) stays unknown instead of summing to 0.
    token_count:
      e.inputTokens == null && e.outputTokens == null ? null : (e.inputTokens || 0) + (e.outputTokens || 0),
    created_at: e.occurredAt || e.createdAt,
    user: e.user ? { email: e.user.email, name: e.user.name, avatarUrl: e.user.avatarUrl } : undefined,
    suggested_user: e.suggestedUser ? { email: e.suggestedUser.email, name: e.suggestedUser.name, avatarUrl: e.suggestedUser.avatarUrl } : null,
    unmatched_author: e.unmatchedAuthor ?? null,
    project: e.project ? { name: e.project.name } : undefined,
    project_id: e.project?.id,
    repository: e.repository
      ? { id: e.repository.id, name: e.repository.name, fullName: e.repository.fullName }
      : null,
    model: e.model,
    ingest_channel: e.ingestChannel,
  };
}

const UNKNOWN_INITIALS = "U";

// Solid chart fills — /20 tints read as grey on the dark sidebar and failed QA's
// "initials on colored circle" check.
const AVATAR_CHART_FALLBACK_CLASSES = [
  "bg-chart-1 text-white",
  "bg-chart-2 text-white",
  "bg-chart-3 text-white",
  "bg-chart-4 text-white",
  "bg-chart-5 text-white",
] as const;

/** Figma default: neutral grey circle when no photo. */
export const AVATAR_MUTED_FALLBACK_CLASS = "bg-muted text-muted-foreground";

/**
 * Generate 2-character initials from a display name or email prefix.
 */
export function getInitials(name?: string | null, email?: string): string {
  if (name) {
    return name
      .split(" ")
      .map((w) => w[0])
      .filter(Boolean)
      .join("")
      .toUpperCase()
      .slice(0, 2);
  }
  return email?.slice(0, 2).toUpperCase() ?? UNKNOWN_INITIALS;
}

export type AvatarFallbackTone = "muted" | "chart";

/**
 * Initials fallback circle classes.
 * - `chart` (default): stable hashed chart-token colors (AIX-134 AC)
 * - `muted`: single grey tone when a surface needs a neutral fallback
 */
export function avatarFallbackClass(
  seed?: string | null,
  tone: AvatarFallbackTone = "chart",
): string {
  if (tone === "muted") return AVATAR_MUTED_FALLBACK_CLASS;

  const value = seed?.trim() || UNKNOWN_INITIALS;
  let hash = 0;
  for (let i = 0; i < value.length; i++) {
    hash = (hash * 31 + value.charCodeAt(i)) | 0;
  }
  const index = Math.abs(hash) % AVATAR_CHART_FALLBACK_CLASSES.length;
  return AVATAR_CHART_FALLBACK_CLASSES[index];
}

/**
 * Return a member's display name, falling back to the email local-part.
 */
export function getMemberDisplayName(member: { name?: string | null; email: string }): string {
  return member.name ?? member.email.split("@")[0];
}

/** Resolve user id from an organization membership (API nests id under `user`). */
export function organizationMemberUserId(member: {
  userId?: string;
  user_id?: string;
  user?: { id?: string };
}): string | undefined {
  return member.userId ?? member.user_id ?? member.user?.id;
}

/**
 * Humanize a tool name for display
 * Converts snake_case/kebab-case to Title Case with proper casing for known tools
 */
/**
 * True for an event received from Aixle Flow: the partner ingest channel, whether Flow sent its own
 * usage record or relayed the agent's telemetry.
 */
export function isFlowEvent(ingestChannel: string | null | undefined): boolean {
  return ingestChannel === "partner";
}

export function humanizeToolName(toolName: string | undefined | null): string {
  if (!toolName) return "Unknown Tool";

  const normalized = toolName.toLowerCase().trim();

  // Check for known tool names first
  if (TOOL_NAME_MAP[normalized]) {
    return TOOL_NAME_MAP[normalized];
  }

  // Fallback: convert snake_case/kebab-case to Title Case
  return toolName
    .replace(/[_-]/g, " ")
    .replace(/\b\w/g, (char) => char.toUpperCase());
}

// Series colors follow the Chart Color System (provider hue, model-tier shade) — see
// lib/chart-colors.ts. Re-exported here so existing `@/lib/utils` imports keep working.
export { getToolColor } from "./chart-colors";

/**
 * Color for a model series. Models are shades of their provider's hue; pass every model shown
 * in the same chart as `visibleModels` so two versions of one tier get distinct shades.
 */
export { getModelColor as getSeriesColor } from "./chart-colors";

// Only allow http/https URLs to prevent javascript: / data: XSS via user-controlled hrefs.
export function isSafeUrl(url: string | null | undefined): url is string {
  if (!url) return false;
  try {
    const { protocol } = new URL(url);
    return protocol === "https:" || protocol === "http:";
  } catch {
    return false;
  }
}
