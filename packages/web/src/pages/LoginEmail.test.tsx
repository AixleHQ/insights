import { StrictMode } from "react";
import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { LoginEmail } from "./LoginEmail";

const mockLoginWithEmail = vi.fn();
const mockNavigate = vi.fn();
let authState: { isAuthenticated: boolean; isLoading: boolean; error?: Error | null } = {
  isAuthenticated: false,
  isLoading: false,
};

vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({ ...authState, loginWithEmail: mockLoginWithEmail }),
}));

vi.mock("react-router-dom", async (importOriginal) => {
  const actual = await importOriginal<typeof import("react-router-dom")>();
  return { ...actual, useNavigate: () => mockNavigate };
});

function renderAt(url: string) {
  return render(
    <StrictMode>
      <MemoryRouter initialEntries={[url]}>
        <LoginEmail />
      </MemoryRouter>
    </StrictMode>
  );
}

describe("LoginEmail (redirect to Keycloak-hosted login)", () => {
  beforeEach(() => {
    mockLoginWithEmail.mockReset();
    mockNavigate.mockReset();
    authState = { isAuthenticated: false, isLoading: false };
  });

  it("forwards to the Keycloak login exactly once, even under StrictMode", async () => {
    renderAt("/login/email");
    await waitFor(() => expect(mockLoginWithEmail).toHaveBeenCalledTimes(1));
    expect(mockLoginWithEmail).toHaveBeenCalledWith(undefined);
  });

  it("passes a safe redirect through as the return target", async () => {
    renderAt("/login/email?redirect=%2Forganizations%2F1%2Fsettings");
    await waitFor(() =>
      expect(mockLoginWithEmail).toHaveBeenCalledWith("/organizations/1/settings")
    );
  });

  it("drops an unsafe redirect", async () => {
    renderAt("/login/email?redirect=https%3A%2F%2Fevil.example");
    await waitFor(() => expect(mockLoginWithEmail).toHaveBeenCalledWith(undefined));
  });

  it("does not start a login while auth is loading", () => {
    authState = { isAuthenticated: false, isLoading: true };
    renderAt("/login/email");
    expect(mockLoginWithEmail).not.toHaveBeenCalled();
  });

  it("navigates to the target instead when already authenticated", async () => {
    authState = { isAuthenticated: true, isLoading: false };
    renderAt("/login/email?redirect=%2Fprojects");
    await waitFor(() => expect(mockNavigate).toHaveBeenCalledWith("/projects", { replace: true }));
    expect(mockLoginWithEmail).not.toHaveBeenCalled();
  });

  it("falls back to /login when starting the Keycloak redirect failed", async () => {
    const { rerender } = renderAt("/login/email");
    await waitFor(() => expect(mockLoginWithEmail).toHaveBeenCalledTimes(1));
    authState = { isAuthenticated: false, isLoading: false, error: new Error("metadata") };
    rerender(
      <StrictMode>
        <MemoryRouter initialEntries={["/login/email"]}>
          <LoginEmail />
        </MemoryRouter>
      </StrictMode>
    );
    await waitFor(() => expect(mockNavigate).toHaveBeenCalledWith("/login", { replace: true }));
  });
});
