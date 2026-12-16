import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { DeviceActivation } from "./DeviceActivation";

const h = vi.hoisted(() => ({
  auth: {
    isAuthenticated: false,
    isLoading: false,
    loginWithEmail: vi.fn(async () => {}),
  } as {
    isAuthenticated: boolean;
    isLoading: boolean;
    loginWithEmail: ReturnType<typeof vi.fn>;
  },
  silentRenew: vi.fn(),
}));

vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => h.auth,
}));

vi.mock("@/lib/auth", () => ({
  silentRenew: () => h.silentRenew(),
}));

vi.mock("@/lib/config", () => ({
  config: {
    keycloakUrl: "http://localhost:8080",
    keycloakRealm: "db90",
  },
}));

function LoginProbe() {
  const location = useLocation();
  return <div>Login Page{location.search}</div>;
}

function renderDevice(initialEntry = "/device") {
  return render(
    <MemoryRouter initialEntries={[initialEntry]}>
      <Routes>
        <Route path="/device" element={<DeviceActivation />} />
        <Route path="/login" element={<LoginProbe />} />
      </Routes>
    </MemoryRouter>
  );
}

describe("DeviceActivation", () => {
  beforeEach(() => {
    h.auth = {
      isAuthenticated: false,
      isLoading: false,
      loginWithEmail: vi.fn(async () => {}),
    };
    h.silentRenew.mockReset();
    h.silentRenew.mockResolvedValue({ access_token: "at" });
  });

  it("redirects unauthenticated users to /login with device return path", () => {
    renderDevice("/device?user_code=ABCD-1234");
    expect(screen.getByText(/Login Page/)).toBeInTheDocument();
    expect(screen.getByText(/\?redirect=%2Fdevice%3Fuser_code%3DABCD-1234/)).toBeInTheDocument();
    expect(screen.queryByText(/Authorize CLI Access/i)).not.toBeInTheDocument();
  });

  it("redirects unauthenticated users to /login without user_code when absent", () => {
    renderDevice("/device");
    expect(screen.getByText(/Login Page/)).toBeInTheDocument();
    expect(screen.getByText(/\?redirect=%2Fdevice$/)).toBeInTheDocument();
  });

  it("shows a spinner while auth is loading", () => {
    h.auth = { ...h.auth, isAuthenticated: false, isLoading: true };
    const { container } = renderDevice();
    expect(container.querySelector(".animate-spin")).toBeInTheDocument();
    expect(screen.queryByText(/Login Page/)).not.toBeInTheDocument();
  });

  it("shows authorize UI when authenticated and Keycloak SSO is available", async () => {
    h.auth = { ...h.auth, isAuthenticated: true, isLoading: false };
    renderDevice("/device?user_code=WXYZ-9999");
    expect(await screen.findByText(/Authorize CLI Access/i)).toBeInTheDocument();
    expect(screen.getByDisplayValue("WXYZ-9999")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Authorize Device/i })).toBeEnabled();
    expect(h.auth.loginWithEmail).not.toHaveBeenCalled();
  });

  it("re-establishes SSO on the Keycloak page (no IdP hint) when silent renew finds no session", async () => {
    h.auth = { ...h.auth, isAuthenticated: true, isLoading: false };
    h.silentRenew.mockResolvedValue(null);
    renderDevice("/device?user_code=WXYZ-9999");

    await waitFor(() => {
      expect(h.auth.loginWithEmail).toHaveBeenCalledWith("/device?user_code=WXYZ-9999");
    });
    expect(screen.queryByText(/Authorize CLI Access/i)).not.toBeInTheDocument();
  });

  it("shows invalid-code banner when redirected back with ?error=invalid_code", async () => {
    h.auth = { ...h.auth, isAuthenticated: true, isLoading: false };
    renderDevice("/device?error=invalid_code&user_code=BAD-CODE");
    expect(await screen.findByText(/Invalid code — please check the code and try again/i)).toBeInTheDocument();
    expect(screen.getByDisplayValue("BAD-CODE")).toBeInTheDocument();
  });

  it("clears the invalid-code banner when the user edits the code", async () => {
    h.auth = { ...h.auth, isAuthenticated: true, isLoading: false };
    renderDevice("/device?error=invalid_code");
    expect(await screen.findByText(/Invalid code — please check the code and try again/i)).toBeInTheDocument();

    await userEvent.type(screen.getByLabelText(/Device Code/i), "ABCD-1234");

    expect(screen.queryByText(/Invalid code — please check the code and try again/i)).not.toBeInTheDocument();
  });

  it("sends the user to Keycloak device URL on authorize", async () => {
    h.auth = { ...h.auth, isAuthenticated: true, isLoading: false };
    let navigatedTo = "";
    vi.stubGlobal("location", {
      ...window.location,
      set href(value: string) {
        navigatedTo = value;
      },
      get href() {
        return navigatedTo;
      },
    });
    renderDevice("/device?user_code=WXYZ-9999");

    await userEvent.click(await screen.findByRole("button", { name: /Authorize Device/i }));

    expect(navigatedTo).toBe(
      "http://localhost:8080/realms/db90/device?user_code=WXYZ-9999"
    );
    vi.unstubAllGlobals();
  });
});
