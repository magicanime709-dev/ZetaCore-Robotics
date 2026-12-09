// Logged-in user asks for a fresh private-login QR token (valid 60 seconds).
import { admin, getCaller, handle, hex, json, sha256 } from "../_shared/util.ts";

Deno.serve(handle(async (req) => {
  const user = await getCaller(req);
  if (!user) return json({ error: "Not logged in" }, 401);
  const a = admin();
  const { data: p } = await a.from("profiles").select("status").eq("id", user.id).single();
  if (p?.status !== "approved") return json({ error: "Account is not active" }, 403);

  // Rotating: older unused tokens stop working. (Requests already in progress are left alone.)
  await a.from("qr_tokens").update({ status: "revoked" }).eq("user_id", user.id).eq("status", "pending");

  const token = hex(32); // 256 bits of randomness; only its hash is stored
  const expires_at = new Date(Date.now() + 60_000).toISOString();
  const { error } = await a.from("qr_tokens").insert({ user_id: user.id, token_hash: await sha256(token), expires_at });
  if (error) return json({ error: error.message }, 500);
  return json({ token, expires_at });
}));