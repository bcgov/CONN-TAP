/**
 * Log an action the signed-in user took in the browser, e.g.
 * logActivity("download", { chart: "Spend by BGE", format: "csv" }).
 * The server only accepts the actions listed in app/api/activity/route.ts.
 * Failures are ignored so logging never gets in the way of the user.
 */
export function logActivity(action: string, details?: Record<string, unknown>): void {
  fetch("/api/activity", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ action, details: { ...details, page: window.location.pathname } }),
  }).catch(() => {});
}
