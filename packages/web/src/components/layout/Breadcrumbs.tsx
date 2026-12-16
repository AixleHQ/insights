import { Fragment } from "react";
import { Link, useLocation } from "react-router-dom";
import { ChevronRight } from "lucide-react";
import {
  Breadcrumb,
  BreadcrumbItem,
  BreadcrumbLink,
  BreadcrumbList,
  BreadcrumbPage,
  BreadcrumbSeparator,
} from "@/components/ui/breadcrumb";
import { useOrg } from "@/contexts/OrgContext";
import { useMember, useMemberStats } from "@/hooks/useApi";

interface BreadcrumbConfig {
  label: string;
  href?: string;
}

const routeLabels: Record<string, string> = {
  events: "Events",
  projects: "Projects",
  integrations: "Integrations",
  members: "Members",
  team: "Team",
  settings: "Settings",
  new: "New",
  invite: "Invite",
  alerts: "Alerts",
};

function isResourceId(segment: string): boolean {
  return /^[0-9a-f-]{36}$/i.test(segment) || /^\d+$/.test(segment);
}

function useBreadcrumbs(): BreadcrumbConfig[] {
  const location = useLocation();
  const { currentOrg } = useOrg();
  const pathSegments = location.pathname.split("/").filter(Boolean);

  const memberId =
    pathSegments[0] === "members" && pathSegments[1] && isResourceId(pathSegments[1])
      ? pathSegments[1]
      : undefined;
  const { data: member } = useMember(currentOrg?.id || "", memberId || "");
  // GET /members/:id answers 200 for any org member, so the name is shown only once the
  // viewer is allowed to see the profile (the stats call shares the page's policy rule and
  // query key, so it costs no extra request). A forbidden profile keeps the generic label.
  const { isSuccess: canViewProfile } = useMemberStats(currentOrg?.id || "", memberId || "", "all");
  const memberLabel = canViewProfile
    ? member?.user?.name || member?.user?.email?.split("@")[0] || "Detail"
    : "Detail";

  if (pathSegments.length === 0) {
    return [{ label: "Dashboard" }];
  }

  const crumbs: BreadcrumbConfig[] = [];

  let currentPath = "";
  pathSegments.forEach((segment, index) => {
    currentPath += `/${segment}`;
    const isLast = index === pathSegments.length - 1;

    if (isResourceId(segment)) {
      crumbs.push({
        label: memberId && segment === memberId ? memberLabel : "Detail",
        href: isLast ? undefined : currentPath,
      });
    } else {
      crumbs.push({
        label: routeLabels[segment] || segment.charAt(0).toUpperCase() + segment.slice(1),
        href: isLast ? undefined : currentPath,
      });
    }
  });

  return crumbs;
}

export function Breadcrumbs() {
  const crumbs = useBreadcrumbs();

  if (crumbs.length === 0) {
    return null;
  }

  return (
    <Breadcrumb>
      <BreadcrumbList>
        {crumbs.map((crumb, index) => {
          const isLast = index === crumbs.length - 1;

          return (
            <Fragment key={index}>
              {index > 0 && (
                <BreadcrumbSeparator>
                  <ChevronRight className="size-3.5" />
                </BreadcrumbSeparator>
              )}
              <BreadcrumbItem>
                {isLast ? (
                  <BreadcrumbPage>{crumb.label}</BreadcrumbPage>
                ) : (
                  <BreadcrumbLink asChild>
                    <Link to={crumb.href || "/"}>{crumb.label}</Link>
                  </BreadcrumbLink>
                )}
              </BreadcrumbItem>
            </Fragment>
          );
        })}
      </BreadcrumbList>
    </Breadcrumb>
  );
}
