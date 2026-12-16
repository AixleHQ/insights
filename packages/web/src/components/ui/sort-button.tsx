import React from "react";
import { ArrowUpDown, ArrowUp, ArrowDown } from "lucide-react";
import { cn } from "@/lib/utils";

export type SortDirection = "asc" | "desc";

interface SortButtonProps<T extends string> {
  field: T;
  currentField?: T;
  currentDirection?: SortDirection;
  onSort?: (field: T) => void;
  /** Align with numeric columns (Events, Cost). */
  align?: "start" | "end";
  className?: string;
  children: React.ReactNode;
}

/**
 * Table-header sort control. Uses caption + mono so it matches plain
 * (non-sortable) column titles — not the larger `type-label` Button styles.
 */
export function SortButton<T extends string>({
  field,
  currentField,
  currentDirection,
  onSort,
  align = "start",
  className,
  children,
}: SortButtonProps<T>) {
  const isActive = currentField === field;

  return (
    <button
      type="button"
      className={cn(
        "group inline-flex h-7 items-center gap-1 rounded-md type-caption font-medium font-mono-display text-muted-foreground transition-colors hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        // End-aligned: fill the header cell and pin the label to the right edge.
        align === "end" && "w-full justify-end",
        className,
      )}
      onClick={() => onSort?.(field)}
    >
      {children}
      {isActive ? (
        currentDirection === "asc" ? (
          <ArrowUp className="size-3 shrink-0" />
        ) : (
          <ArrowDown className="size-3 shrink-0" />
        )
      ) : (
        <ArrowUpDown
          className={cn(
            "size-3 shrink-0 opacity-0 transition-opacity group-hover:opacity-50",
            // Don't reserve space on end-aligned headers until hover
            align === "end" && "w-0 group-hover:w-3",
          )}
        />
      )}
    </button>
  );
}
