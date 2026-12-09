// NEW device polls for the decision. On approval it receives a ONE-TIME sign-in token (single use).
// Deploy with --no-verify-jwt (the poll_secret proves this is the device that made the request).
import { admin, audit, handle, json, sha256 } from "../_shared/util.ts";

Deno.serve(handle(async (req) => {
  const { request_id, poll_secret } = await req.json().catch(() => ({}));
  if (typeof request_id !== "string" || typeof poll_secret !== "string") return json({ status: "invalid" }, 400);
  const a = admin();
  const { data: r } = await a.from("qr_tokens").select("*").eq("id", request_id).maybeSingle();
  if (!r || !r.request_secret_hash || r.request_secret_hash !== await sha256(poll_secret)) return json({ status: "invalid" }, 404);

  const expired = new Date(r.expires_at).getTime() < Date.now();
  if (r.status === "requested") return json({ status: expired ? "expired" : "waiting" });
  if (r.status === "denied") return json({ status: "denied" });
  if (r.status !== "approved" || expired) return json({ status: "expired" });

  // Account must still be approved at the moment of login.
  const { data: p } = await a.from("profiles").select("status,email").eq("id", r.user_id).single();
  if (p?.status !== "approved" || !p.email) {
    await a.from("qr_tokens").update({ status: "revoked" }).eq("id", r.id);
    return json({ status: "denied" });
  }
  // Single use: exactly one caller can flip approved -> used.
  const { data: claimed } = await a.from("qr_tokens").update({ status: "used", used_at: new Date().toISOString() })
    .eq("id", r.id).eq("status", "approved").select("id").maybeSingle();
  if (!claimed) return json({ status: "expired" });

  const { data: link, error } = await a.auth.admin.generateLink({ type: "magiclink", email: p.email });
  const token_hash = link?.properties?.hashed_token;
  if (error || !token_hash) return json({ status: "error" }, 500);
  await audit(a, r.user_id, "qr.login_completed", r.id);
  return json({ status: "approved", token_hash });
}));