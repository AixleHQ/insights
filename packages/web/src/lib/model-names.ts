/**
 * Model display names (smoke bug #285) — turns raw model IDs into readable labels.
 * Pure and total: never throws and always returns a non-empty string. Colors and React keys
 * keep using the raw ID; only rendered text goes through this helper.
 */

const UNKNOWN_LABEL = "Unknown model";
const OTHER_LABEL = "Other";
const OTHER_BUCKETS = new Set(["other", "others", "other models"]);

const TIER_LABEL: Record<string, string> = { opus: "Opus", sonnet: "Sonnet", haiku: "Haiku" };

const dotted = (version: string) => version.replace(/-/g, ".");

/** Strips the provider prefix (up to the last "/"), a date suffix and "-latest". */
function stripId(id: string): string {
  const withoutProvider = id.slice(id.lastIndexOf("/") + 1);
  return withoutProvider
    .replace(/[-@]\d{4}-\d{2}-\d{2}$/, "")
    .replace(/[-@]\d{8}$/, "")
    .replace(/-latest$/, "")
    .trim();
}

function knownName(id: string): string | null {
  // Claude: claude-sonnet-4-5, claude-opus-4
  let m = /^claude-(opus|sonnet|haiku)-(\d+(?:[-.]\d+)?)$/.exec(id);
  if (m) return `Claude ${TIER_LABEL[m[1]]} ${dotted(m[2])}`;
  // Claude legacy: claude-3-5-sonnet
  m = /^claude-(\d+(?:[-.]\d+)?)-(opus|sonnet|haiku)$/.exec(id);
  if (m) return `Claude ${TIER_LABEL[m[2]]} ${dotted(m[1])}`;
  // OpenAI
  m = /^gpt-4\.1(?:-(mini|nano))?$/.exec(id);
  if (m) return m[1] ? `GPT-4.1 ${m[1]}` : "GPT-4.1";
  if (id === "gpt-4o") return "GPT-4o";
  if (id === "gpt-4o-mini") return "GPT-4o mini";
  if (id === "o3" || id === "o4-mini") return id;
  // Gemini
  m = /^gemini-(\d+(?:\.\d+)?)-(pro|flash|flash-lite)$/.exec(id);
  if (m) {
    const tier = m[2].replace(/(^|-)([a-z])/g, (_s, sep: string, c: string) => `${sep ? " " : ""}${c.toUpperCase()}`);
    return `Gemini ${m[1]} ${tier}`;
  }
  return null;
}

export function getModelDisplayName(id: string | null | undefined, apiDisplayName?: string | null): string {
  const raw = (id ?? "").trim();
  const lower = raw.toLowerCase();
  if (!raw || lower === "unknown") return UNKNOWN_LABEL;
  if (OTHER_BUCKETS.has(lower)) return OTHER_LABEL;

  const stripped = stripId(lower);
  const known = knownName(stripped);
  if (known) return known;

  // The API hint (e.g. the OpenRouter "provider/model" rebuild) only applies when the map has no match.
  const hint = (apiDisplayName ?? "").trim();
  if (hint) {
    const hintStripped = stripId(hint.toLowerCase());
    return knownName(hintStripped) ?? (stripId(hint) || hint);
  }
  return stripId(raw) || raw;
}
