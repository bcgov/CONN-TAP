import { NextRequest, NextResponse } from "next/server";
import { type ActivityAction, logActivity } from "@/lib/server/activity-log";
import { getCurrentSession } from "@/lib/server/auth";

// Actions the browser may log. The rest (e.g. sign_in) are only logged by the
// server, so they can't be faked from the browser.
const BROWSER_ACTIONS: Set<ActivityAction> = new Set(["download"]);

const MAX_FILE_BYTES = 10 * 1024 * 1024;

export async function POST(request: NextRequest) {
  if (!(await getCurrentSession())) {
    return NextResponse.json({ detail: "Unauthorized" }, { status: 401 });
  }

  const form = await request.formData();
  const action = form.get("action") as ActivityAction;
  if (!BROWSER_ACTIONS.has(action)) {
    return NextResponse.json({ detail: `Unknown action: ${action}` }, { status: 400 });
  }

  const file = form.get("file") as File | null;
  if (file && file.size > MAX_FILE_BYTES) {
    return NextResponse.json({ detail: "File too large" }, { status: 413 });
  }

  await logActivity(action, {
    details: JSON.parse(form.get("details") as string),
    file: file ? Buffer.from(await file.arrayBuffer()) : undefined,
  });
  return new NextResponse(null, { status: 204 });
}
