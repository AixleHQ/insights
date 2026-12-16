import { useState } from "react"
import { Avatar, AvatarFallback, AvatarImage } from "@/components/ui/avatar"
import { RoleBadge } from "@/components/ui/role-badge"
import type { MemberRole } from "@/contexts/OrgContext"
import { avatarFallbackClass, cn, getInitials, type AvatarFallbackTone } from "@/lib/utils"

export interface AvatarWithBadgeProps {
  src?: string | null
  name?: string | null
  email?: string
  size?: "sm" | "md" | "lg"
  badge?: MemberRole
  /** "stacked" = badge below avatar (default); "inline" = badge beside avatar */
  layout?: "stacked" | "inline"
  /** Initials circle tone when no photo — defaults to chart colors (AIX-134 AC). */
  fallbackTone?: AvatarFallbackTone
  className?: string
}

const SIZE_MAP = { sm: "sm", md: undefined, lg: "lg" } as const

export function AvatarWithBadge({
  src,
  name,
  email,
  size = "md",
  badge,
  layout = "stacked",
  fallbackTone = "chart",
  className,
}: AvatarWithBadgeProps) {
  const avatarSize = SIZE_MAP[size]
  const seed = name || email
  const photoSrc = src?.trim() || undefined
  // Track which src failed so a new URL retries without resetting state in an effect
  // (react-hooks/set-state-in-effect).
  const [failedSrc, setFailedSrc] = useState<string | undefined>(undefined)
  const showPhoto = Boolean(photoSrc) && failedSrc !== photoSrc

  return (
    <div
      data-slot="avatar-with-badge"
      className={cn(
        "inline-flex items-center",
        layout === "stacked" ? "flex-col gap-1.5" : "flex-row gap-2",
        className
      )}
    >
      <Avatar size={avatarSize} className="shrink-0">
        {showPhoto && (
          <AvatarImage
            src={photoSrc}
            alt={name ?? email ?? "User"}
            onLoadingStatusChange={(status) => {
              if (status === "error" && photoSrc) setFailedSrc(photoSrc)
            }}
          />
        )}
        <AvatarFallback className={cn("font-medium", avatarFallbackClass(seed, fallbackTone))}>
          {getInitials(name, email)}
        </AvatarFallback>
      </Avatar>
      {badge && <RoleBadge role={badge} size={size === "lg" ? "md" : "sm"} />}
    </div>
  )
}
