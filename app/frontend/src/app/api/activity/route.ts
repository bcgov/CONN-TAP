import { NextRequest, NextResponse } from "next/server";
import { type ActivityAction, logActivity } from "@/lib/server/activity-log";
import { getCurrentSession } from "@/lib/server/auth";

// Actions the browser may log. The rest (e.g. sign_in) are only logged by the
// server, so they can't be faked from the browser.
const BROWSER_ACTIONS: Set<ActivityAction> = new Set(["download"]);

export async function POST(request: NextRequest) {
  if (!(await getCurrentSession())) {
    return NextResponse.json({ detail: "Unauthorized" }, { status: 401 });
  }

  const { action, details } = await request.json().catch(() => ({}));
  if (!BROWSER_ACTIONS.has(action)) {
    return NextResponse.json({ detail: `Unknown action: ${action}` }, { status: 400 });
  }

  await logActivity(action, typeof details === "object" ? details : undefined);
  return new NextResponse(null, { status: 204 });
}
