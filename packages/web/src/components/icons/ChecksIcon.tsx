import { useId, type SVGProps } from "react";
import { cn } from "@/lib/utils";

const FRONT_CHECK = "M7 12l5 5 10-10";
const BACK_CHECK = "M2 12l5 5 10-10";

/**
 * Tabler `checks` with a Figma-style knockout: the right tick sits in front
 * and cuts the left tick’s stroke where they overlap.
 */
export function ChecksIcon({ className, ...props }: SVGProps<SVGSVGElement>) {
  const maskId = `checks-knockout-${useId()}`;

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
      data-slot="checks-icon"
      {...props}
    >
      <defs>
        <mask id={maskId} maskUnits="userSpaceOnUse">
          <rect width="24" height="24" fill="white" />
          <path
            d={FRONT_CHECK}
            fill="none"
            stroke="black"
            strokeWidth="3.5"
            strokeLinecap="round"
            strokeLinejoin="round"
          />
        </mask>
      </defs>
      <path d={BACK_CHECK} mask={`url(#${maskId})`} />
      <path d={FRONT_CHECK} />
    </svg>
  );
}
