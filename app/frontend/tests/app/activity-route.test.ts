import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("@/lib/server/activity-log", () => ({ logActivity: vi.fn() }));
vi.mock("@/lib/server/auth", () => ({ getCurrentSession: vi.fn() }));

import { logActivity } from "@/lib/server/activity-log";
import { getCurrentSession } from "@/lib/server/auth";
import { POST } from "@/app/api/activity/route";

function postActivity(body: unknown) {
  return POST(
    new NextRequest("https://tap.test/api/activity", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  );
}

describe("POST /api/activity", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(getCurrentSession).mockResolvedValue({ userId: "7" } as never);
  });

  it("logs an action the browser may log", async () => {
    const details = { chart: "Spend by BGE", format: "csv", page: "/dashboard" };

    const response = await postActivity({ action: "download", details });

    expect(response.status).toBe(204);
    expect(logActivity).toHaveBeenCalledWith("download", details);
  });

  it("refuses actions only the server logs, so they can't be faked", async () => {
    const response = await postActivity({ action: "sign_in" });

    expect(response.status).toBe(400);
    expect(logActivity).not.toHaveBeenCalled();
  });

  it("refuses when nobody is signed in", async () => {
    vi.mocked(getCurrentSession).mockResolvedValue(null);

    const response = await postActivity({ action: "download" });

    expect(response.status).toBe(401);
    expect(logActivity).not.toHaveBeenCalled();
  });
});
