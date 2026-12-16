import { describe, expect, it } from "vitest";
import {
  getModelColor,
  getModelTier,
  getProviderForModel,
  getProviderForTool,
  getToolColor,
} from "./chart-colors";
import { getSeriesColor, getToolColor as getToolColorFromUtils } from "./utils";

const chart = (name: string) => `var(--color-chart-${name})`;

describe("getToolColor", () => {
  it.each([
    ["claude_code", chart("provider-anthropic")],
    ["claude-code", chart("provider-anthropic")],
    ["anthropic", chart("provider-anthropic")],
    ["anthropic_api", chart("tool-anthropic-api")],
    ["claude_ai", chart("tool-claude-ai")],
    ["openai", chart("provider-openai")],
    ["openai_api", chart("provider-openai")],
    ["codex", chart("provider-openai")],
    ["gemini", chart("provider-google")],
    ["gemini_cli", chart("provider-google")],
    ["gemini_api", chart("provider-google")],
    ["cursor", chart("provider-cursor")],
    ["bedrock", chart("provider-bedrock")],
    ["bedrock_api", chart("provider-bedrock")],
    ["amazon_q", chart("provider-bedrock")],
    ["openrouter", chart("provider-gateway")],
    ["openrouter_api", chart("provider-gateway")],
  ])("maps %s to its provider hue", (tool, expected) => {
    expect(getToolColor(tool)).toBe(expected);
  });

  it.each(["github_copilot", "kiro", "aider", "windsurf", "cody", "otel", "custom", "something-new"])(
    "puts named tool %s outside the palette on the unmapped gray",
    (tool) => {
      expect(getToolColor(tool)).toBe(chart("model-unmapped"));
    },
  );

  it.each(["other", "Others"])("keeps the %s bucket on the provider-other gray", (tool) => {
    expect(getToolColor(tool)).toBe(chart("provider-other"));
  });

  it("normalizes case and whitespace", () => {
    expect(getToolColor("  Claude_Code ")).toBe(chart("provider-anthropic"));
  });

  it("falls back to other for empty input", () => {
    expect(getToolColor(null)).toBe(chart("provider-other"));
    expect(getToolColor(undefined)).toBe(chart("provider-other"));
    expect(getToolColor("")).toBe(chart("provider-other"));
  });

  it("is re-exported from utils", () => {
    expect(getToolColorFromUtils("cursor")).toBe(chart("provider-cursor"));
  });

  it("only returns semantic chart tokens", () => {
    for (const tool of ["claude_code", "cursor", "kiro", "openrouter_api", "anthropic_api"]) {
      expect(getToolColor(tool)).toMatch(/^var\(--color-chart-[a-z-]+\)$/);
    }
  });
});

describe("getProviderForTool", () => {
  it("groups tools under the provider that bills them", () => {
    expect(getProviderForTool("claude_code")).toBe("anthropic");
    expect(getProviderForTool("codex")).toBe("openai");
    expect(getProviderForTool("openrouter_api")).toBe("gateway");
    expect(getProviderForTool("github_copilot")).toBe("other");
  });
});

describe("getModelTier", () => {
  it.each([
    ["claude-opus-4", "premium"],
    ["claude-sonnet-4-6", "standard"],
    ["claude-3-5-sonnet-20241022", "standard"],
    ["claude-haiku-3-5", "light"],
    ["gpt-4.1", null],
  ])("%s → %s", (model, tier) => {
    expect(getModelTier(model)).toBe(tier);
  });
});

describe("getProviderForModel", () => {
  it.each([
    ["claude-opus-4", "anthropic"],
    ["gpt-4.1", "openai"],
    ["o3-mini", "openai"],
    ["gemini-2.5-pro", "google"],
    ["grok-4.6", "other"],
    ["mistral-large", "other"],
    ["", "other"],
  ])("%s → %s", (model, provider) => {
    expect(getProviderForModel(model)).toBe(provider);
  });
});

describe("getModelColor", () => {
  it("uses the Anthropic shade ladder by tier", () => {
    expect(getModelColor("claude-opus-4")).toBe(chart("model-premium"));
    expect(getModelColor("claude-sonnet-4-6")).toBe(chart("model-standard"));
    expect(getModelColor("claude-haiku-3-5")).toBe(chart("model-light"));
  });

  it("uses the provider hue for an Anthropic model without a known tier", () => {
    expect(getModelColor("claude-2")).toBe(chart("provider-anthropic"));
  });

  it("gives OpenAI flagship the provider hue and mini models gray", () => {
    expect(getModelColor("gpt-4.1")).toBe(chart("provider-openai"));
    expect(getModelColor("gpt-4.1-mini")).toBe(chart("model-openai-mini"));
    expect(getModelColor("gpt-5-nano")).toBe(chart("model-openai-mini"));
  });

  it("colors Gemini models with the Google hue", () => {
    expect(getModelColor("gemini-2.5-pro")).toBe(chart("provider-google"));
  });

  it("keeps unmapped-provider models apart from the Other bucket", () => {
    expect(getModelColor("grok-4.6")).toBe(chart("model-unmapped"));
    expect(getModelColor("Other")).toBe(chart("provider-other"));
    expect(getModelColor(null)).toBe(chart("provider-other"));
  });

  it("steps an older version of a tier one shade lighter when both are shown", () => {
    const visible = ["claude-sonnet-5", "claude-sonnet-4-6", "grok-4.6"];
    expect(getModelColor("claude-sonnet-5", visible)).toBe(chart("model-standard"));
    expect(getModelColor("claude-sonnet-4-6", visible)).toBe(chart("model-light"));
  });

  it("ignores date stamps when comparing versions", () => {
    const visible = ["claude-3-5-sonnet-20241022", "claude-sonnet-4-20250514"];
    expect(getModelColor("claude-sonnet-4-20250514", visible)).toBe(chart("model-standard"));
    expect(getModelColor("claude-3-5-sonnet-20241022", visible)).toBe(chart("model-light"));
  });

  it("never goes lighter than the light shade", () => {
    const visible = ["claude-haiku-4", "claude-haiku-3-5"];
    expect(getModelColor("claude-haiku-3-5", visible)).toBe(chart("model-light"));
  });

  it("is re-exported from utils as getSeriesColor", () => {
    expect(getSeriesColor("claude-opus-4")).toBe(chart("model-premium"));
  });
});
