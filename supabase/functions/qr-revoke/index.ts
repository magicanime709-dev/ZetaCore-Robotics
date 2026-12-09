// Owner revokes every unused/in-flight private QR login for their account.
import { admin, audit, getCaller, handle, json } from "../_shared/util.ts";

Deno.serve(handle(async (req) => {
  const user = await getCaller(req);
  if (!user) return json({ error: "Not logged in" }, 401);
  const a = admin();
  const { data } = await a.from("qr_tokens").update({ status: "revoked" }).eq("user_id", user.id)
    .in("status", ["pending", "requested", "approved"]).select("id");
  await audit(a, user.id, "qr.revoked", user.id, { count: data?.length ?? 0 });
  return json({ ok: true, revoked: data?.length ?? 0 });
}));