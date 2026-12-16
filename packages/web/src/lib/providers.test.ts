import { describe, it, expect } from "vitest";
import { availableProviders } from "./providers";

describe("availableProviders descriptions", () => {
  it("describes Gemini without promising an AI gateway", () => {
    const gemini = availableProviders.find((p) => p.id === "gemini");
    expect(gemini?.description).toBe("Track Google Gemini API usage");
  });

  it("never mentions the Aixle Insights AI Gateway", () => {
    for (const provider of availableProviders) {
      expect(provider.description).not.toMatch(/Aixle Insights AI Gateway/i);
    }
  });

  it("keeps the OpenRouter gateway description", () => {
    const openrouter = availableProviders.find((p) => p.id === "openrouter");
    expect(openrouter?.description).toBe("Multi-model AI gateway tracking");
  });
});
