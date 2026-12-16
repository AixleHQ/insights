import { type SVGProps } from "react";
import { cn } from "@/lib/utils";

/**
 * Official Git logo outline (Figma):
 * root at upper-left (10 o'clock) → bottom-center + mid-right branches.
 */
export function GitIcon({ className, ...props }: SVGProps<SVGSVGElement>) {
  return (
    <svg
      xmlns="http://www.w3.org/2000/svg"
      viewBox="0 0 24 24"
      fill="none"
      className={cn(className)}
      aria-hidden="true"
      {...props}
    >
      {/* Diamond — rx=1.5 matches Figma's near-angular corners */}
      <rect
        x="4.5"
        y="4.5"
        width="15"
        height="15"
        rx="1.5"
        transform="rotate(45 12 12)"
        stroke="currentColor"
        strokeWidth="2.1"
      />
      {/* Root — upper-left */}
      <circle cx="10" cy="8" r="1.65" fill="currentColor" />
      {/* Bottom-center */}
      <circle cx="12" cy="17" r="1.65" fill="currentColor" />
      {/* Mid-right */}
      <circle cx="16.5" cy="12" r="1.65" fill="currentColor" />
      {/* Extension: root → top-left diamond border */}
      <line x1="8.83" y1="6.83" x2="7.9" y2="5.9"
            stroke="currentColor" strokeWidth="2.0" strokeLinecap="round" />
      {/* Trunk: root → bottom */}
      <line x1="10" y1="9.65" x2="12" y2="15.35"
            stroke="currentColor" strokeWidth="2.0" strokeLinecap="round" />
      {/* Branch: trunk midpoint → right node */}
      <line x1="10.82" y1="12" x2="14.85" y2="12"
            stroke="currentColor" strokeWidth="2.0" strokeLinecap="round" />
    </svg>
  );
}
