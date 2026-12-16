import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, it, expect, vi } from "vitest";
import { render, screen, act } from "@testing-library/react";
import { toast } from "sonner";
import { Toaster } from "./sonner";

vi.mock("@/contexts/ThemeContext", () => ({
  useTheme: () => ({ resolvedTheme: "light" }),
}));

const LONG_MESSAGE =
  "Too many events (more than 25,000). Narrow the date range or add filters.";

describe("Toaster wrapping (AIX-847 export-limit toast)", () => {
  it("lets long titles and descriptions wrap instead of overflowing", async () => {
    render(<Toaster />);

    act(() => {
      toast.error(LONG_MESSAGE, { description: "https://example.com/" + "a".repeat(120) });
    });

    const title = await screen.findByText(LONG_MESSAGE);
    const description = await screen.findByText(/^https:\/\/example\.com\//);

    for (const el of [title, description]) {
      expect(el.className).toContain("break-words");
      expect(el.className).not.toContain("whitespace-nowrap");
    }
  });

  it("caps the toast width to the viewport", async () => {
    render(<Toaster />);
    act(() => {
      toast.error("Width probe");
    });
    await screen.findByText("Width probe");

    const toaster = document.querySelector("[data-sonner-toaster]") as HTMLElement;
    expect(toaster.style.getPropertyValue("--width")).toBe("min(28rem, calc(100vw - 2rem))");
  });
});

describe("Toaster stylesheet (AIX-847 staging regression)", () => {
  it("does not force toast title/description onto one line", () => {
    const css = readFileSync(resolve(__dirname, "../../index.css"), "utf8");
    const rule = css.match(/\[data-title\],[^{]*\[data-description\]\s*\{([^}]*)\}/);
    expect(rule).not.toBeNull();
    expect(rule![1]).not.toContain("nowrap");
    expect(rule![1]).toContain("white-space: normal");
    expect(rule![1]).toContain("overflow-wrap: anywhere");
  });
});
