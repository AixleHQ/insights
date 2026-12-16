import type { CSSProperties } from "react";
import { Check, CircleAlert } from "lucide-react";
import { Toaster as Sonner, type ToasterProps } from "sonner";
import { useTheme } from "@/contexts/ThemeContext";

export function Toaster(props: ToasterProps) {
  const { resolvedTheme } = useTheme();

  return (
    <Sonner
      theme={resolvedTheme}
      position="bottom-right"
      closeButton
      className="toaster group"
      icons={{
        success: <Check className="size-4 text-success" strokeWidth={2.5} />,
        error: <CircleAlert className="size-4 text-destructive" />,
      }}
      style={
        {
          "--normal-bg": "var(--popover)",
          "--normal-text": "var(--popover-foreground)",
          "--normal-border": "var(--border)",
          "--width": "min(28rem, calc(100vw - 2rem))",
        } as CSSProperties
      }
      toastOptions={{
        classNames: {
          toast: "items-start border bg-popover text-popover-foreground shadow-lg",
          title: "type-label text-foreground whitespace-normal break-words",
          description: "type-caption text-muted-foreground whitespace-normal break-words",
          closeButton: "border-0 bg-transparent text-muted-foreground shadow-none",
          success: "text-foreground",
          error: "text-foreground",
          icon: "mt-0.5",
        },
      }}
      {...props}
    />
  );
}
