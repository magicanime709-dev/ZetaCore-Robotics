// NEW device submits a scanned token. This does NOT log anyone in: it only asks the owner's
// already-logged-in device for approval. Deploy with --no-verify-jwt (the token is the credential).
import { admin, audit, handle, hex, json, sha256 } from "../_shared/util.ts";

Deno.serve(handle(async (req) => {
  const { token } = await req.json().catch(() => ({}));
  if (typeof token !== "string" || !/^[a-f0-9]{64}$/.test(token)) return json({ error: "Invalid or expired code" }, 400);
  const a = admin();
  const secret = hex(32); // known only to the requesting device; needed to collect the login later
  const code = String(1000 + (crypto.getRandomValues(new Uint32Array(1))[0] % 9000));
  const info = {
    ua: (req.headers.get("user-agent") ?? "").slice(0, 200),
    ip: (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim(),
  };
  const now = new Date().toISOString();
  // Atomic: only one request can ever claim a given pending token.
  const { data } = await a.from("qr_tokens").update({
    status: "requested", request_secret_hash: await sha256(secret), verify_code: code,
    request_info: info, requested_at: now, expires_at: new Date(Date.now() + 120_000).toISOString(),
  }).eq("token_hash", await sha256(token)).eq("status", "pending").gt("expires_at", now).select("id,user_id").maybeSingle();
  if (!data) return json({ error: "Invalid or expired code" }, 400);
  await audit(a, data.user_id, "qr.login_requested", data.id, info);
  return json({ request_id: data.id, poll_secret: secret, verify_code: code });
}));