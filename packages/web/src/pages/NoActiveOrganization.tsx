import { useAuth } from "@/contexts/AuthContext";
import { Button } from "@/components/ui/button";

export default function NoActiveOrganization() {
  const { logout } = useAuth();

  return (
    <div className="flex min-h-screen flex-col items-center justify-center gap-6 p-8">
      <div className="max-w-md w-full space-y-6 text-center">
        <h1 className="text-2xl font-semibold">No active organization</h1>
        <p className="text-muted-foreground">
          Your organizations are inactive or unavailable. Ask your admin for an
          invitation or to restore your access.
        </p>

        <Button variant="ghost" className="w-full" onClick={logout}>
          Log out
        </Button>
      </div>
    </div>
  );
}
