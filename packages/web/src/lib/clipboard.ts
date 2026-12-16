/**
 * Copies text that has to be fetched first. Browsers only grant clipboard access
 * during the click that started it, and Safari revokes it once an `await` has
 * passed, so the pending text is handed over as a promise where `ClipboardItem`
 * allows it and awaited before `writeText` elsewhere.
 */
export async function copyTextFromPromise(getText: () => Promise<string>): Promise<void> {
  if (typeof ClipboardItem !== "undefined" && navigator.clipboard?.write) {
    const text = getText().then((value) => new Blob([value], { type: "text/plain" }));
    await navigator.clipboard.write([new ClipboardItem({ "text/plain": text })]);
    return;
  }
  await navigator.clipboard.writeText(await getText());
}
