import { Link } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { AppRoutes } from "@/lib/routes";

// Shared page chrome: the "← Dashboard" back link, the page title and subtitle, plus the page's
// filters and controls. From `sm` up it is a two-column grid: `filters` sit on the title's row and
// `controls` (pills / segmented toggles) on the subtitle's row, both pinned to the right edge so
// they never drift left when the row is narrow. On mobile everything stacks in reading order.
export function ChartDetailHeader({
  title,
  subtitle,
  filters,
  controls,
}: {
  title: string;
  subtitle?: string;
  filters?: React.ReactNode;
  controls?: React.ReactNode;
}) {
  return (
    <div className="grid grid-cols-1 gap-y-2 sm:grid-cols-[minmax(0,1fr)_auto] sm:gap-x-6">
      <Link
        to={AppRoutes.dashboard}
        className="inline-flex items-center gap-1 justify-self-start text-sm text-muted-foreground hover:text-foreground sm:col-span-2"
      >
        <ArrowLeft className="size-4" />
        Dashboard
      </Link>
      <h1 className="type-h1 sm:col-start-1 sm:row-start-2 sm:self-center">{title}</h1>
      {subtitle && (
        <p className="type-caption max-w-md text-muted-foreground sm:col-start-1 sm:row-start-3">{subtitle}</p>
      )}
      {filters && (
        <div className="flex justify-start sm:col-start-2 sm:row-start-2 sm:self-center sm:justify-end">{filters}</div>
      )}
      {controls && (
        <div className="flex justify-start sm:col-start-2 sm:row-start-3 sm:self-start sm:justify-end">{controls}</div>
      )}
    </div>
  );
}
