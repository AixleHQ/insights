/**
 * Chart Color System (AIX-877) — series colors for tools, providers and models.
 *
 * Rules (Figma "Chart Color System — Documentation", see docs/design/chart-colors.md):
 * - Hue = who: each provider owns a hue and its tools inherit it.
 * - Shade = which: model tiers are shades of the provider hue (Opus darkest, Haiku lightest).
 * - Gateways and anything unmapped stay neutral gray.
 *
 * Every function returns a `var(--color-chart-…)` reference so the value follows the active
 * theme and works in Recharts props, inline styles and SVG alike. Never return hex/hsl here.
 */

export type ChartProvider =
  | "anthropic"
  | "openai"
  | "google"
  | "cursor"
  | "bedrock"
  | "gateway"
  | "other";

export type ModelTier = "premium" | "standard" | "light";

// Spelled out in full (not built from a template): Tailwind v4 only emits --color-* theme
// variables whose names it finds literally in the sources, so a computed name resolves to nothing.

const PROVIDER_COLOR: Record<ChartProvider, string> = {
  anthropic: "var(--color-chart-provider-anthropic)",
  openai: "var(--color-chart-provider-openai)",
  google: "var(--color-chart-provider-google)",
  cursor: "var(--color-chart-provider-cursor)",
  bedrock: "var(--color-chart-provider-bedrock)",
  gateway: "var(--color-chart-provider-gateway)",
  other: "var(--color-chart-provider-other)",
};

/** Tool / integration / billing-provider slug → provider that bills it. */
const TOOL_PROVIDER: Record<string, ChartProvider> = {
  // Anthropic
  anthropic: "anthropic",
  claude_code: "anthropic",
  "claude-code": "anthropic",
  anthropic_api: "anthropic",
  claude_ai: "anthropic",
  "claude-ai": "anthropic",
  // OpenAI
  openai: "openai",
  openai_api: "openai",
  codex: "openai",
  chatgpt: "openai",
  // Google
  google: "google",
  gemini: "google",
  gemini_api: "google",
  gemini_cli: "google",
  "gemini-cli": "google",
  // Cursor
  cursor: "cursor",
  cursor_api: "cursor",
  // AWS
  bedrock: "bedrock",
  bedrock_api: "bedrock",
  amazon_q: "bedrock",
  "amazon-q": "bedrock",
  // Gateways — neutral so the underlying model's provider keeps its hue
  openrouter: "gateway",
  openrouter_api: "gateway",
};

/**
 * Tools that share the Anthropic hue are told apart by shade
 * (Claude Code = provider shade, Admin API one step lighter, Claude.ai lightest).
 */
const TOOL_SHADE_OVERRIDE: Record<string, string> = {
  anthropic_api: "var(--color-chart-tool-anthropic-api)",
  claude_ai: "var(--color-chart-tool-claude-ai)",
  "claude-ai": "var(--color-chart-tool-claude-ai)",
};

const normalize = (value: string | undefined | null) => (value ?? "").toLowerCase().trim();

const OTHER_BUCKETS = new Set(["other", "others", "other models"]);
const UNMAPPED_COLOR = "var(--color-chart-model-unmapped)";

export function getProviderForTool(toolName: string | undefined | null): ChartProvider {
  return TOOL_PROVIDER[normalize(toolName)] ?? "other";
}

export function getProviderColor(provider: ChartProvider): string {
  return PROVIDER_COLOR[provider];
}

/**
 * Color for a tool or billing-provider series (Usage by tool, provider legends).
 * Same split as models (Figma Usage by model: grok-4.6 vs Other): the "Other" bucket keeps the
 * provider-other gray, while a named tool outside the palette (GitHub Copilot, Windsurf, …) takes
 * the lighter unmapped gray so it never reads as the Other bar next to it.
 */
export function getToolColor(toolName: string | undefined | null): string {
  const key = normalize(toolName);
  if (!key || OTHER_BUCKETS.has(key)) return PROVIDER_COLOR.other;
  const provider = getProviderForTool(key);
  return TOOL_SHADE_OVERRIDE[key] ?? (provider === "other" ? UNMAPPED_COLOR : PROVIDER_COLOR[provider]);
}

const TIER_ORDER: ModelTier[] = ["premium", "standard", "light"];

const TIER_COLOR: Record<ModelTier, string> = {
  premium: "var(--color-chart-model-premium)",
  standard: "var(--color-chart-model-standard)",
  light: "var(--color-chart-model-light)",
};

/** Anthropic model tier from a model id (`claude-opus-4`, `claude-3-5-sonnet-20241022`, …). */
export function getModelTier(model: string | undefined | null): ModelTier | null {
  const id = normalize(model);
  if (id.includes("opus")) return "premium";
  if (id.includes("sonnet")) return "standard";
  if (id.includes("haiku")) return "light";
  return null;
}

/** Provider a model belongs to, from its id. Unknown vendors (grok, mistral, llama…) → other. */
export function getProviderForModel(model: string | undefined | null): ChartProvider {
  const id = normalize(model);
  if (!id) return "other";
  if (id.startsWith("claude") || getModelTier(id) !== null) return "anthropic";
  if (/^(gpt|o\d|chatgpt|codex|text-|davinci)/.test(id)) return "openai";
  if (id.startsWith("gemini")) return "google";
  return "other";
}

/** Version numbers inside a model id, ignoring date stamps: `claude-sonnet-4-6` → [4, 6]. */
function modelVersion(model: string): number[] {
  return (model.match(/\d+/g) ?? []).filter((n) => n.length < 6).map(Number);
}

function compareVersions(a: number[], b: number[]): number {
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    const diff = (a[i] ?? 0) - (b[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

/**
 * Color for a model series (Usage by model, model legends).
 *
 * `visibleModels` — every model drawn in the same chart. When two versions of one tier are
 * shown together (e.g. sonnet-4-6 and sonnet-5), the newer keeps the tier shade and each older
 * one steps one shade lighter (temporary rule from the Figma document, pending design).
 */
export function getModelColor(
  model: string | undefined | null,
  visibleModels: readonly string[] = [],
): string {
  const id = normalize(model);
  if (!id || OTHER_BUCKETS.has(id)) return PROVIDER_COLOR.other;

  const provider = getProviderForModel(id);
  if (provider === "openai") {
    return /mini|nano/.test(id) ? "var(--color-chart-model-openai-mini)" : PROVIDER_COLOR.openai;
  }
  if (provider === "google") return PROVIDER_COLOR.google;
  if (provider !== "anthropic") return UNMAPPED_COLOR;

  const tier = getModelTier(id);
  if (tier === null) return PROVIDER_COLOR.anthropic;

  const sameTierNewer = visibleModels
    .map(normalize)
    .filter((other) => other !== id && getModelTier(other) === tier)
    .filter((other) => compareVersions(modelVersion(other), modelVersion(id)) > 0).length;

  const step = Math.min(TIER_ORDER.indexOf(tier) + sameTierNewer, TIER_ORDER.length - 1);
  return TIER_COLOR[TIER_ORDER[step]];
}
