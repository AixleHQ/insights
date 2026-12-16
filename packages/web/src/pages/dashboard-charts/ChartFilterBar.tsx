import { useMemo } from "react";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { ProjectFilterDropdown } from "@/components/dashboard";
import { getLast12Months } from "@/lib/dashboardUtils";
import { humanizeToolName } from "@/lib/utils";
import type { DashboardPeriod } from "@/lib/types";

function PeriodSelect({ value, onChange }: { value: DashboardPeriod; onChange: (p: DashboardPeriod) => void }) {
  const months = useMemo(() => getLast12Months(), []);
  const selectValue = value.type === "all_time" ? "all_time" : value.value;
  return (
    <Select
      value={selectValue}
      onValueChange={(v) => onChange(v === "all_time" ? { type: "all_time" } : { type: "month", value: v })}
    >
      <SelectTrigger className="h-9 w-36" aria-label="Period">
        <SelectValue />
      </SelectTrigger>
      <SelectContent>
        <SelectItem value="all_time">All Time</SelectItem>
        {months.map((m) => (
          <SelectItem key={m.value} value={m.value}>
            {m.label}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

function ProviderSelect({
  value,
  options,
  onChange,
}: {
  value: string | undefined;
  options: string[];
  onChange: (v: string | undefined) => void;
}) {
  return (
    <Select value={value ?? "all"} onValueChange={(v) => onChange(v === "all" ? undefined : v)}>
      <SelectTrigger className="h-9 w-40" aria-label="Provider">
        <SelectValue placeholder="All Providers" />
      </SelectTrigger>
      <SelectContent>
        <SelectItem value="all">All Providers</SelectItem>
        {options.map((p) => (
          <SelectItem key={p} value={p}>
            {humanizeToolName(p)}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

// Shared period / project / provider filter bar for the full-screen chart detail pages. Each
// filter is optional so a page can hide one it can't honor; all state lives in the URL via the
// page's useSetDashboardChartParams calls. Page-specific controls (pills / toggles) are passed to
// ChartDetailHeader's `controls` slot instead, so they sit on their own right-aligned row.
export function ChartFilterBar({
  orgId,
  period,
  onPeriodChange,
  projectId,
  onProjectChange,
  provider,
  providerOptions,
  onProviderChange,
}: {
  orgId: string;
  period: DashboardPeriod;
  onPeriodChange: (p: DashboardPeriod) => void;
  projectId?: string;
  onProjectChange?: (v: string | undefined) => void;
  provider?: string;
  providerOptions?: string[];
  onProviderChange?: (v: string | undefined) => void;
}) {
  return (
    <div className="flex flex-wrap items-center justify-end gap-2">
      <PeriodSelect value={period} onChange={onPeriodChange} />
      {onProjectChange && (
        <ProjectFilterDropdown
          orgId={orgId}
          value={projectId}
          onChange={onProjectChange}
          className="h-9 w-40"
        />
      )}
      {onProviderChange && (
        <ProviderSelect value={provider} options={providerOptions ?? []} onChange={onProviderChange} />
      )}
    </div>
  );
}
