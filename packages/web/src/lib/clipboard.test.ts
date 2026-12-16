import { afterEach, describe, expect, it, vi } from "vitest";
import { copyTextFromPromise } from "./clipboard";

describe("copyTextFromPromise", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("falls back to awaiting the text before writeText without ClipboardItem", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    vi.stubGlobal("ClipboardItem", undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });

    await copyTextFromPromise(async () => "secret");

    expect(writeText).toHaveBeenCalledWith("secret");
  });

  it("hands the pending text to the clipboard as a promise when ClipboardItem exists", async () => {
    const write = vi.fn().mockResolvedValue(undefined);
    class FakeClipboardItem {
      items: Record<string, Promise<Blob>>;
      constructor(items: Record<string, Promise<Blob>>) {
        this.items = items;
      }
    }
    vi.stubGlobal("ClipboardItem", FakeClipboardItem);
    Object.defineProperty(navigator, "clipboard", { value: { write }, configurable: true });

    await copyTextFromPromise(async () => "secret");

    const [[[item]]] = write.mock.calls as [[[FakeClipboardItem]]];
    const blob = await item.items["text/plain"];
    const text = await new Promise<string>((resolve) => {
      const reader = new FileReader();
      reader.onload = () => resolve(String(reader.result));
      reader.readAsText(blob);
    });
    expect(text).toBe("secret");
  });

  it("rejects when the text cannot be fetched, leaving the clipboard untouched", async () => {
    const writeText = vi.fn();
    vi.stubGlobal("ClipboardItem", undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });

    await expect(
      copyTextFromPromise(async () => {
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");
    expect(writeText).not.toHaveBeenCalled();
  });
});
