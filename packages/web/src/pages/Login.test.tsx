import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { Login } from "./Login";

const mockLogin = vi.fn();
const mockLoginWithEmail = vi.fn();
const mockNavigate = vi.fn();
let mockIsAuthenticated = false;

vi.mock("../contexts/AuthContext", () => ({
  useAuth: () => ({
    isAuthenticated: mockIsAuthenticated,
    isLoading: false,
    login: mockLogin,
    loginWithEmail: mockLoginWithEmail,
  }),
}));

vi.mock("react-router-dom", async (importOriginal) => {
  const actual = await importOriginal<typeof import("react-router-dom")>();
  return { ...actual, useNavigate: () => mockNavigate };
});

describe("Login (Landing)", () => {
  beforeEach(() => {
    mockLogin.mockReset();
    mockLoginWithEmail.mockReset();
    mockNavigate.mockReset();
    mockIsAuthenticated = false;
  });

  it("renders the three auth CTAs", () => {
    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>
    );

    expect(screen.getByRole("button", { name: /continue with google/i })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /continue with email/i })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /continue with passkey/i })).toBeInTheDocument();
  });

  it("passkey button is disabled", () => {
    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>
    );

    const passkey = screen.getByRole("button", { name: /continue with passkey/i });
    expect(passkey).toBeDisabled();
  });

  it("passes the redirect query param through to login()", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login?redirect=/invitations/tok-123"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /continue with google/i }));

    expect(mockLogin).toHaveBeenCalledWith("/invitations/tok-123");
  });

  it("calls login() without a redirect target when none is present", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /continue with google/i }));

    expect(mockLogin).toHaveBeenCalledWith(undefined);
  });

  it("ignores an unsafe redirect query param", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login?redirect=http://evil.com"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /continue with google/i }));

    expect(mockLogin).toHaveBeenCalledWith(undefined);
  });

  it("Continue with Email starts the Keycloak-hosted login", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /continue with email/i }));

    expect(mockLoginWithEmail).toHaveBeenCalledWith(undefined);
    expect(mockNavigate).not.toHaveBeenCalled();
  });

  it("Sign Up link navigates to /signup", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /sign up/i }));

    expect(mockNavigate).toHaveBeenCalledWith("/signup");
  });

  it("full-page navigates to an admin redirect target when already authenticated", () => {
    mockIsAuthenticated = true;
    const assignSpy = vi.fn();
    vi.stubGlobal("location", { ...window.location, assign: assignSpy });

    render(
      <MemoryRouter initialEntries={["/login?redirect=/admin/login"]}>
        <Login />
      </MemoryRouter>
    );

    expect(assignSpy).toHaveBeenCalledWith("/admin/login");

    vi.unstubAllGlobals();
  });

  it("shows Continue with Email for CLI device auth redirects and keeps the device return path", async () => {
    const user = userEvent.setup();
    render(
      <MemoryRouter initialEntries={["/login?redirect=%2Fdevice%3Fuser_code%3DABCD-1234"]}>
        <Login />
      </MemoryRouter>
    );

    await user.click(screen.getByRole("button", { name: /continue with email/i }));

    expect(mockLoginWithEmail).toHaveBeenCalledWith("/device?user_code=ABCD-1234");
  });

  it("shows email option for non-device redirects", () => {
    render(
      <MemoryRouter initialEntries={["/login?redirect=/invitations/tok-123"]}>
        <Login />
      </MemoryRouter>
    );

    expect(screen.getByRole("button", { name: /continue with email/i })).toBeInTheDocument();
  });
});
