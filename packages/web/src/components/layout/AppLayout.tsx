import type { CSSProperties } from "react";
import { Outlet } from "react-router-dom";
import { SidebarProvider, SidebarInset } from "@/components/ui/sidebar";
import { AppSidebar } from "./AppSidebar";
import { Header } from "./Header";
import { OfflineBanner } from "./OfflineBanner";
import { PendingInvitationsBanner } from "./PendingInvitationsBanner";
import { RouteErrorBoundary } from "../RouteErrorBoundary";
import { useImpersonation } from "../../contexts/ImpersonationContext";

export function AppLayout() {
  const { isImpersonating } = useImpersonation();

  return (
    <SidebarProvider
      style={{ "--sidebar-width-icon": "3.5rem" } as CSSProperties}
    >
      <AppSidebar />
      <SidebarInset className={`flex flex-col h-svh overflow-hidden ${isImpersonating ? "pt-10" : ""}`}>
        <OfflineBanner />
        <PendingInvitationsBanner />
        <Header />
        <main className="flex-1 overflow-auto pb-[env(safe-area-inset-bottom)]">
          <div className="container mx-auto px-4 py-6 md:px-6">
            <RouteErrorBoundary>
              <Outlet />
            </RouteErrorBoundary>
          </div>
        </main>
      </SidebarInset>
    </SidebarProvider>
  );
}
