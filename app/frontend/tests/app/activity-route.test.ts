import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("@/lib/server/activity-log", () => ({ logActivity: vi.fn() }));
vi.mock("@/lib/server/auth", () => ({ getCurrentSession: vi.fn() }));

import { logActivity } from "@/lib/server/activity-log";
import { getCurrentSession } from "@/lib/server/auth";
import { POST } from "@/app/api/activity/route";

function postActivity(fields: Record<string, string | Blob>) {
  const form = new FormData();
  for (const [name, value] of Object.entries(fields)) form.append(name, value);
  return POST(new NextRequest("https://tap.test/api/activity", { method: "POST", body: form }));
}

describe("POST /api/activity", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(getCurrentSession).mockResolvedValue({ userId: "7" } as never);
  });

  it("logs a download with its details and file", async () => {
    const details = { chart: "Spend by BGE", format: "csv", page: "/dashboard" };

    const response = await postActivity({
      action: "download",
      details: JSON.stringify(details),
      file: new Blob(["BGE,Spend\nHealth,100"], { type: "text/csv" }),
    });

    expect(response.status).toBe(204);
    expect(logActivity).toHaveBeenCalledWith("download", {
      details,
      file: Buffer.from("BGE,Spend\nHealth,100"),
    });
  });

  it("refuses actions only the server logs, so they can't be faked", async () => {
    const response = await postActivity({ action: "sign_in" });

    expect(response.status).toBe(400);
    expect(logActivity).not.toHaveBeenCalled();
  });

  it("refuses files over the size limit", async () => {
    const response = await postActivity({
      action: "download",
      file: new Blob([new Uint8Array(10 * 1024 * 1024 + 1)]),
    });

    expect(response.status).toBe(413);
    expect(logActivity).not.toHaveBeenCalled();
  });

  it("refuses when nobody is signed in", async () => {
    vi.mocked(getCurrentSession).mockResolvedValue(null);

    const response = await postActivity({ action: "download" });

    expect(response.status).toBe(401);
    expect(logActivity).not.toHaveBeenCalled();
  });
});
