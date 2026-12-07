import "server-only";

import { getCurrentSession } from "./auth";
import { query } from "./db";

/**
 * Actions users take that don't change data, kept in audit.activity_log
 * (alembic 017_activity_log). Changes to data are logged by the database
 * itself, in audit.record_version. Add new actions here.
 */
export type ActivityAction = "sign_in" | "sign_out" | "download";

export interface ActivityOptions {
  /** Anything worth keeping about the action, e.g. { chart: "Spend by BGE", format: "csv" }. */
  details?: Record<string, unknown>;
  /** For downloads, the downloaded file exactly as the user got it. */
  file?: Buffer;
  /** Only needed when signing in, before the session exists. */
  userId?: string;
}

/** Log an action by the signed-in user. */
export async function logActivity(
  action: ActivityAction,
  { details, file, userId }: ActivityOptions = {},
): Promise<void> {
  const loggedUserId = userId ?? (await getCurrentSession())?.userId ?? null;

  await query("INSERT INTO audit.activity_log (user_id, action, details, file) VALUES ($1, $2, $3, $4)", [
    loggedUserId,
    action,
    details ? JSON.stringify(details) : null,
    file ?? null,
  ]);
}
