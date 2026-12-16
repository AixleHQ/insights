import { useEffect, useRef, useState } from "react";
import { Check, Copy } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";

export function CopyButton({
  label,
  value,
  onCopy,
  idleText = "Copy",
  className = "shrink-0",
  disabled = false,
}: {
  label: string;
  value?: string;
  /** Replaces the clipboard write when the value has to be fetched or copied elsewhere. */
  onCopy?: () => void | Promise<void>;
  idleText?: string;
  className?: string;
  disabled?: boolean;
}) {
  const [copied, setCopied] = useState(false);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => () => {
    if (timerRef.current) clearTimeout(timerRef.current);
  }, []);

  const handleCopy = async () => {
    try {
      if (onCopy) await onCopy();
      else await navigator.clipboard.writeText(value ?? "");
      setCopied(true);
      timerRef.current = setTimeout(() => setCopied(false), 2000);
    } catch {
      // clipboard access denied — non-critical
    }
  };

  return (
    <Button
      variant="outline"
      size="sm"
      onClick={handleCopy}
      disabled={disabled}
      aria-label={copied ? `Copied ${label}` : `Copy ${label}`}
      className={className}
    >
      {copied ? <Check className="size-3.5 mr-1" /> : <Copy className="size-3.5 mr-1" />}
      {copied ? "Copied" : idleText}
    </Button>
  );
}

export function CopyableSnippet({
  label,
  value,
  scrollable = false,
  disabled = false,
  stacked = false,
  className,
}: {
  label: string;
  value: string;
  scrollable?: boolean;
  /** Disables copying (e.g. an expired pairing code). */
  disabled?: boolean;
  /** Puts the Copy button below the value at full width (for short codes that must not wrap). */
  stacked?: boolean;
  /** Extra classes for the value block (e.g. larger type for a one-time code). */
  className?: string;
}) {
  return (
    <div className={cn("flex gap-2", stacked ? "flex-col items-stretch" : "items-start")}>
      <pre
        className={cn(
          "text-xs bg-muted rounded p-3 overflow-x-auto whitespace-pre-wrap break-all",
          !stacked && "flex-1",
          scrollable && "max-h-64 overflow-y-auto",
          className,
        )}
        aria-label={label}
      >
        {value}
      </pre>
      <CopyButton
        label={label}
        value={value}
        disabled={disabled}
        className={stacked ? "w-full" : "shrink-0 mt-0.5"}
      />
    </div>
  );
}
