import { beforeEach, describe, expect, it, vi } from "vitest";

const { query, getCurrentSession } = vi.hoisted(() => ({ query: vi.fn(), getCurrentSession: vi.fn() }));

vi.mock("@/lib/server/db", () => ({ query }));
vi.mock("@/lib/server/auth", () => ({ getCurrentSession }));

import { logActivity } from "@/lib/server/activity-log";

describe("logActivity", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("logs the action and its file for the signed-in user", async () => {
    getCurrentSession.mockResolvedValue({ userId: "7" });
    const details = { chart: "Spend by BGE", format: "csv" };
    const file = Buffer.from("BGE,Spend\nHealth,100");

    await logActivity("download", { details, file });

    expect(query).toHaveBeenCalledWith(expect.stringContaining("audit.activity_log"), [
      "7",
      "download",
      JSON.stringify(details),
      file,
    ]);
  });

  it("uses the given user while signing in, without looking up the session", async () => {
    await logActivity("sign_in", { userId: "7" });

    expect(getCurrentSession).not.toHaveBeenCalled();
    expect(query).toHaveBeenCalledWith(expect.any(String), ["7", "sign_in", null, null]);
  });

  it("logs with no user when nobody is signed in", async () => {
    getCurrentSession.mockResolvedValue(null);

    await logActivity("sign_out");

    expect(query).toHaveBeenCalledWith(expect.any(String), [null, "sign_out", null, null]);
  });
});
