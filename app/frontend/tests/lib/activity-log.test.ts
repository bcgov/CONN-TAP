import { beforeEach, describe, expect, it, vi } from "vitest";

const { query, getCurrentSession } = vi.hoisted(() => ({ query: vi.fn(), getCurrentSession: vi.fn() }));

vi.mock("@/lib/server/db", () => ({ query }));
vi.mock("@/lib/server/auth", () => ({ getCurrentSession }));

import { logActivity } from "@/lib/server/activity-log";

describe("logActivity", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("logs the action for the signed-in user", async () => {
    getCurrentSession.mockResolvedValue({ userId: "7" });

    await logActivity("download", { format: "csv", chart: "Spend by BGE" });

    expect(query).toHaveBeenCalledWith(expect.stringContaining("audit.activity_log"), [
      "7",
      "download",
      JSON.stringify({ format: "csv", chart: "Spend by BGE" }),
    ]);
  });

  it("uses the given user while signing in, without looking up the session", async () => {
    await logActivity("sign_in", undefined, "7");

    expect(getCurrentSession).not.toHaveBeenCalled();
    expect(query).toHaveBeenCalledWith(expect.any(String), ["7", "sign_in", null]);
  });

  it("logs with no user when nobody is signed in", async () => {
    getCurrentSession.mockResolvedValue(null);

    await logActivity("sign_out");

    expect(query).toHaveBeenCalledWith(expect.any(String), [null, "sign_out", null]);
  });
});
