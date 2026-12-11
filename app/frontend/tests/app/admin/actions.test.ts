import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/server/auth", () => ({ getCurrentSession: vi.fn() }));
vi.mock("@/lib/server/user-organizations", () => ({ setOrganization: vi.fn() }));

import { revalidatePath } from "next/cache";
import { getCurrentSession } from "@/lib/server/auth";
import { setOrganization } from "@/lib/server/user-organizations";
import { setOrganizationAction } from "@/app/(dashboard)/admin/actions";

function signInAs(roles: string[]) {
  vi.mocked(getCurrentSession).mockResolvedValue({ subject: "admin-oid", roles } as never);
}

describe("setOrganizationAction", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("refuses when nobody is signed in", async () => {
    vi.mocked(getCurrentSession).mockResolvedValue(null);

    await expect(setOrganizationAction("user-oid", "Jane", "bge:1")).rejects.toThrow(
      "Only TO admins can assign organizations",
    );
    expect(setOrganization).not.toHaveBeenCalled();
  });

  it("refuses users who are not TO admins", async () => {
    signInAs(["to_viewer", "org_admin"]);

    await expect(setOrganizationAction("user-oid", "Jane", "bge:1")).rejects.toThrow(
      "Only TO admins can assign organizations",
    );
    expect(setOrganization).not.toHaveBeenCalled();
  });

  it.each(["region:1", "bge:abc", "bge:1.5", "bge"])("refuses the unknown organization %s", async (organization) => {
    signInAs(["to_admin"]);

    await expect(setOrganizationAction("user-oid", "Jane", organization)).rejects.toThrow(
      `Unknown organization: ${organization}`,
    );
    expect(setOrganization).not.toHaveBeenCalled();
  });

  it("assigns a BGE", async () => {
    signInAs(["to_admin"]);

    await setOrganizationAction("user-oid", "Jane", "bge:7");

    expect(setOrganization).toHaveBeenCalledWith("user-oid", "Jane", 7, null, "admin-oid");
    expect(revalidatePath).toHaveBeenCalledWith("/admin");
  });

  it("assigns a sub-BGE", async () => {
    signInAs(["to_admin"]);

    await setOrganizationAction("user-oid", "Jane", "sub_bge:42");

    expect(setOrganization).toHaveBeenCalledWith("user-oid", "Jane", null, 42, "admin-oid");
    expect(revalidatePath).toHaveBeenCalledWith("/admin");
  });
});
