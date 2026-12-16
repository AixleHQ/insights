import type { MemberRole } from "@/contexts/OrgContext";
import { roleIcons, roleColors } from "@/lib/role-display";
import { cn } from "@/lib/utils";

export function RoleBadge({
  role,
  size = "md",
  className,
}: {
  role: MemberRole;
  size?: "sm" | "md";
  className?: string;
}) {
  const Icon = roleIcons[role];
  const compact = size === "sm";
  return (
    <span
      className={cn(
        "inline-flex items-center capitalize",
        compact ? "gap-1 type-caption" : "gap-1.5 type-body",
        className,
      )}
    >
      <Icon className={cn(compact ? "size-3" : "size-3.5", roleColors[role])} />
      {role}
    </span>
  );
}
