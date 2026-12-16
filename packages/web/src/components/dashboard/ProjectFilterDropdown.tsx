import type { ProjectWithStats } from "@/lib/types";
import { useProjects } from "@/hooks/useApi";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

interface ProjectFilterDropdownProps {
  orgId: string;
  value: string | undefined;
  onChange: (v: string | undefined) => void;
  /** Label for the unscoped option — F4-S1 / Figma use "All Projects". */
  allLabel?: string;
  // w-48 keeps the trigger fixed-width so it doesn't jump when the selected
  // project name changes length (introduced by AIX-607 fix).
  className?: string;
  /** Pre-filtered project list. If provided, the internal useProjects fetch is ignored. */
  projects?: ProjectWithStats[];
  /** When true, hides "All Projects" and "No Project" options (for non-org-owners
   * who must always have a project_id in stats requests — AIX-843). */
  hideAllOption?: boolean;
}

export function ProjectFilterDropdown({
  orgId,
  value,
  onChange,
  allLabel = "All Projects",
  className = "w-48",
  projects: projectsProp,
  hideAllOption = false,
}: ProjectFilterDropdownProps) {
  // Skip the internal fetch when a pre-filtered list is provided (avoids a redundant
  // TanStack Query subscription — the parent already holds this data).
  const { data: fetchedProjects } = useProjects(projectsProp !== undefined ? "" : orgId);
  const projects = projectsProp !== undefined ? projectsProp : (fetchedProjects ?? []);

  return (
    <Select
      value={value ?? "all"}
      onValueChange={(v) => onChange(v === "all" ? undefined : v)}
    >
      <SelectTrigger className={className}>
        <SelectValue placeholder={allLabel} />
      </SelectTrigger>
      <SelectContent>
        {!hideAllOption && <SelectItem value="all">{allLabel}</SelectItem>}
        {!hideAllOption && <SelectItem value="none">No Project</SelectItem>}
        {projects.map((p) => (
          <SelectItem key={p.id} value={p.id}>
            {p.name}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}
