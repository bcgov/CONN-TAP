import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";

vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard" }));

import { DashboardSidebar } from "@/components/dashboard-sidebar";

describe("DashboardSidebar", () => {
  it("shows only Home by default", () => {
    render(<DashboardSidebar />);

    expect(screen.getByRole("link", { name: "Home" })).toHaveAttribute("aria-current", "page");
    expect(screen.queryByRole("link", { name: "Admin" })).not.toBeInTheDocument();
  });

  it("shows the Admin link when showAdmin is set", () => {
    render(<DashboardSidebar showAdmin />);

    expect(screen.getByRole("link", { name: "Admin" })).toHaveAttribute("href", "/admin");
    expect(screen.getByRole("link", { name: "Admin" })).not.toHaveAttribute("aria-current");
  });
});
