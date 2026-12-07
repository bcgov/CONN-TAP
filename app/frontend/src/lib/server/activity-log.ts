import "server-only";

import { getCurrentSession } from "./auth";
import { query } from "./db";

/**
 * Actions users take that don't change data, kept in audit.activity_log
 * (alembic 018_activity_log). Changes to data are logged by the database
 * itself, in audit.record_version. Add new actions here.
 */
export type ActivityAction = "sign_in" | "sign_out" | "download";

/**
 * Log an action by the signed-in user. details holds anything worth keeping
 * about it, e.g. { format: "csv", chart: "Spend by BGE" }.
 *
 * userId is only needed when signing in, before the session exists.
 */
export async function logActivity(
  action: ActivityAction,
  details?: Record<string, unknown>,
  userId?: string,
): Promise<void> {
  const loggedUserId = userId ?? (await getCurrentSession())?.userId ?? null;

  await query("INSERT INTO audit.activity_log (user_id, action, details) VALUES ($1, $2, $3)", [
    loggedUserId,
    action,
    details ? JSON.stringify(details) : null,
  ]);
}
