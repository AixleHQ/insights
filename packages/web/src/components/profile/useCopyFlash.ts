import { useCallback, useEffect, useRef, useState } from "react";

const COPIED_MS = 2000;
const FAILED_MS = 4000;

/**
 * Clipboard copy with a transient "Copied" flag and a transient failure flag.
 * A refused clipboard write never throws and never leaves a stuck "Copied" label.
 */
export function useCopyFlash() {
  const [copiedKey, setCopiedKey] = useState<string | null>(null);
  const [failedKey, setFailedKey] = useState<string | null>(null);
  const timers = useRef<ReturnType<typeof setTimeout>[]>([]);

  useEffect(() => {
    const pending = timers.current;
    return () => pending.forEach(clearTimeout);
  }, []);

  const copy = useCallback(async (text: string, key: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setFailedKey(null);
      setCopiedKey(key);
      timers.current.push(setTimeout(() => setCopiedKey((k) => (k === key ? null : k)), COPIED_MS));
    } catch {
      setCopiedKey(null);
      setFailedKey(key);
      timers.current.push(setTimeout(() => setFailedKey((k) => (k === key ? null : k)), FAILED_MS));
    }
  }, []);

  return { copiedKey, failedKey, copy };
}
