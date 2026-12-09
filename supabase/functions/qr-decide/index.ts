// The ALREADY-LOGGED-IN owner approves or denies a pending login request.
import { admin, audit, getCaller, handle, json } from "../_shared/util.ts";

Deno.serve(handle(async (req) => {
  const user = await getCaller(req);
  if (!user) return json({ error: "Not logged in" }, 401);
  const { request_id, approve } = await req.json().catch(() => ({}));
  if (typeof request_id !== "string" || typeof approve !== "boolean") return json({ error: "Bad request" }, 400);
  const a = admin();
  const { data } = await a.from("qr_tokens").update({ status: approve ? "approved" : "denied", approved_by: user.id })
    .eq("id", request_id).eq("user_id", user.id).eq("status", "requested")
    .gt("expires_at", new Date().toISOString()).select("id").maybeSingle();
  if (!data) return json({ error: "Request not found or expired" }, 404);
  await audit(a, user.id, approve ? "qr.login_approved" : "qr.login_denied", request_id);
  return json({ ok: true });
}));