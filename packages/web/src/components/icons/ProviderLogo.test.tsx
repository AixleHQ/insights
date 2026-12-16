import { describe, it, expect } from "vitest";
import { render } from "@testing-library/react";
import { ProviderLogo } from "./ProviderLogo";

describe("ProviderLogo", () => {
  it("keeps the icon from being compressed in a flex row (background variant)", () => {
    const { container } = render(<ProviderLogo provider="github" showBackground />);
    const wrapper = container.firstElementChild;
    expect(wrapper?.className).toContain("shrink-0");
  });

  it("keeps the bare image from being compressed in a flex row", () => {
    const { container } = render(<ProviderLogo provider="github" />);
    const img = container.querySelector("img");
    expect(img?.className).toContain("shrink-0");
  });

  it("keeps the fallback initial from being compressed in a flex row", () => {
    const { container } = render(<ProviderLogo provider="unknown-provider" />);
    const fallback = container.firstElementChild;
    expect(fallback?.className).toContain("shrink-0");
  });

  it("uses a muted tile for GitHub so the mark is not a dark square in light theme", () => {
    const { container } = render(<ProviderLogo provider="github" showBackground />);
    const wrapper = container.firstElementChild;
    const img = container.querySelector("img");
    expect(wrapper?.className).toContain("bg-muted");
    expect(wrapper?.className).not.toContain("bg-[#24292f]");
    expect(img?.className).toContain("dark:invert");
  });

  it("uses a full-bleed black tile for the official Cursor logo", () => {
    const { container } = render(<ProviderLogo provider="cursor" showBackground />);
    const wrapper = container.firstElementChild;
    const img = container.querySelector("img");
    expect(wrapper?.className).toContain("bg-black");
    expect(wrapper?.className).toContain("overflow-hidden");
    expect(img?.className).toContain("size-full");
    expect(img?.getAttribute("src")).toContain("/logos/cursor.png");
    expect(img?.className).not.toContain("invert");
  });

  it("uses a full-bleed black tile for the official Claude Code logo", () => {
    const { container } = render(<ProviderLogo provider="claude-code" showBackground />);
    const wrapper = container.firstElementChild;
    const img = container.querySelector("img");
    expect(wrapper?.className).toContain("bg-black");
    expect(wrapper?.className).toContain("overflow-hidden");
    expect(img?.className).toContain("size-full");
    expect(img?.getAttribute("src")).toContain("/logos/claude-code.png");
    expect(img?.className).not.toContain("invert");
  });

  it("resolves copilot_cli to the Copilot logo (no initials fallback) (FLOW-140)", () => {
    const { container } = render(<ProviderLogo provider="copilot_cli" />);
    expect(container.querySelector("img")?.getAttribute("src")).toBe("/logos/copilot.svg");
  });

  it("falls back to initials for grok and antigravity until a vendor logo ships (design D5)", () => {
    for (const provider of ["grok", "antigravity"]) {
      const { container, unmount } = render(<ProviderLogo provider={provider} />);
      expect(container.querySelector("img")).toBeNull();
      expect(container.textContent).toBeTruthy();
      unmount();
    }
  });
});
