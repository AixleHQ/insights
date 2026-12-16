import { useEffect, useRef } from "react";
import { useNavigate } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";

// Org id whose next switch is an intentional deep link (e.g. a sidebar favorite from
// another org) and must not be redirected away by the guard.
let expectedOrgSwitch: string | null = null;

export function expectOrgSwitchTo(orgId: string) {
  expectedOrgSwitch = orgId;
}

export function useOrgNavGuard(redirectTo: string) {
  const { currentOrg } = useOrg();
  const navigate = useNavigate();
  const prevOrgId = useRef(currentOrg?.id);

  useEffect(() => {
    if (prevOrgId.current !== undefined && prevOrgId.current !== currentOrg?.id) {
      if (expectedOrgSwitch !== null && expectedOrgSwitch === currentOrg?.id) {
        expectedOrgSwitch = null;
      } else {
        expectedOrgSwitch = null;
        navigate(redirectTo);
      }
    }
    prevOrgId.current = currentOrg?.id;
  }, [currentOrg?.id, navigate, redirectTo]);
}
