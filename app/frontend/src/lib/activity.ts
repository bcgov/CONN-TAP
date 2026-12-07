/**
 * Log an action the signed-in user took in the browser, e.g.
 * logActivity("download", { details: { chart: "Spend by BGE", format: "csv" }, file }).
 * The server only accepts the actions listed in app/api/activity/route.ts.
 * Failures are ignored so logging never gets in the way of the user.
 */
export function logActivity(
  action: string,
  { details, file }: { details?: Record<string, unknown>; file?: Blob } = {},
): void {
  const form = new FormData();
  form.append("action", action);
  form.append("details", JSON.stringify({ ...details, page: window.location.pathname }));
  if (file) form.append("file", file);

  fetch("/api/activity", { method: "POST", body: form }).catch(() => {});
}
