import { type SVGProps } from "react";
import { cn } from "@/lib/utils";

/**
 * Tabler `shield-check`: shield outline with the check on the bottom-right
 * corner (the stroke is open there), matching Figma Notifications empty state.
 */
export function ShieldCheckIcon({ className, ...props }: SVGProps<SVGSVGElement>) {
  return (
    <svg
      xmlns="http://www.w3.org/2000/svg"
      width="24"
      height="24"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      className={cn("lucide", className)}
      aria-hidden="true"
      data-slot="shield-check-icon"
      {...props}
    >
      <path d="M11.46 20.846A12 12 0 0 1 3.5 6 12 12 0 0 0 12 3a12 12 0 0 0 8.5 3 12 12 0 0 1-.09 7.06" />
      <path d="M15 19l2 2 4-4" />
    </svg>
  );
}
