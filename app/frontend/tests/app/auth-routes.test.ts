import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("@/lib/server/activity-log", () => ({ logActivity: vi.fn() }));
vi.mock("@/lib/server/app-url", () => ({
  appUrl: (path: string) => new URL(path, "https://tap.test"),
  publicRequestUrl: (request: NextRequest) => new URL(request.url),
}));
vi.mock("@/lib/server/oidc", () => ({
  exchangeAuthorizationCode: vi.fn(),
  createLogoutUrl: vi.fn().mockResolvedValue("https://entra.test/logout"),
}));
vi.mock("@/lib/server/auth", () => ({
  consumeOauthState: vi.fn(),
  createSessionFromTokens: vi.fn(),
  extractRoles: (claims: { roles?: string[] } | null) => claims?.roles ?? [],
  hasAuthorizedRole: (roles: string[]) => roles.length > 0,
  setSessionCookie: vi.fn(),
  getCurrentSession: vi.fn(),
  revokeCurrentSession: vi.fn(),
}));

import { logActivity } from "@/lib/server/activity-log";
import {
  consumeOauthState,
  createSessionFromTokens,
  getCurrentSession,
  revokeCurrentSession,
} from "@/lib/server/auth";
import { exchangeAuthorizationCode } from "@/lib/server/oidc";
import { GET as callback } from "@/app/auth/callback/route";
import { POST as logout } from "@/app/auth/logout/route";

describe("sign-in callback", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(consumeOauthState).mockResolvedValue({ pkceVerifier: "v", nonce: "n", returnTo: "/dashboard" } as never);
  });

  it("logs the sign-in with the user's roles", async () => {
    vi.mocked(exchangeAuthorizationCode).mockResolvedValue({ claims: () => ({ roles: ["to_admin"] }) } as never);
    vi.mocked(createSessionFromTokens).mockResolvedValue({ sessionToken: "token", userId: "7" });

    await callback(new NextRequest("https://tap.test/auth/callback?code=c&state=s"));

    expect(logActivity).toHaveBeenCalledWith("sign_in", { details: { roles: ["to_admin"] }, userId: "7" });
  });

  it("logs nothing when the user has no TAP role", async () => {
    vi.mocked(exchangeAuthorizationCode).mockResolvedValue({ claims: () => ({}) } as never);

    await callback(new NextRequest("https://tap.test/auth/callback?code=c&state=s"));

    expect(createSessionFromTokens).not.toHaveBeenCalled();
    expect(logActivity).not.toHaveBeenCalled();
  });
});

describe("logout", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("logs the sign-out before ending the session", async () => {
    vi.mocked(getCurrentSession).mockResolvedValue({ userId: "7" } as never);

    await logout(new NextRequest("https://tap.test/auth/logout", { method: "POST" }));

    expect(logActivity).toHaveBeenCalledWith("sign_out");
    expect(vi.mocked(logActivity).mock.invocationCallOrder[0]).toBeLessThan(
      vi.mocked(revokeCurrentSession).mock.invocationCallOrder[0],
    );
  });

  it("logs nothing when the user was already signed out", async () => {
    vi.mocked(getCurrentSession).mockResolvedValue(null);

    await logout(new NextRequest("https://tap.test/auth/logout", { method: "POST" }));

    expect(logActivity).not.toHaveBeenCalled();
    expect(revokeCurrentSession).toHaveBeenCalled();
  });
});
