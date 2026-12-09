// Deploy: npx supabase functions deploy send-decision-email
// Secrets (set with `npx supabase secrets set`): RESEND_API_KEY, EMAIL_FROM, SITE_URL
// SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY are injected automatically.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });
const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    // 1. Verify the CALLER is a real approver, using their own JWT (not a secret).
    const caller = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: allowed } = await caller.rpc("has_permission", { p: "users.approve" });
    if (allowed !== true) return json({ error: "Forbidden" }, 403);

    const { user_id } = await req.json();
    if (!user_id) return json({ error: "user_id required" }, 400);

    // 2. Read the already-saved decision with the service role (server only).
    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: rr, error } = await admin
      .from("registration_requests")
      .select("status,reject_reason,email_sent_at,profiles!user_id(full_name,email)")
      .eq("user_id", user_id).single();
    if (error || !rr) return json({ error: "Registration not found" }, 404);
    if (rr.status === "pending") return json({ error: "No decision recorded yet" }, 400);
    if (rr.email_sent_at) return json({ ok: true, skipped: "already sent" });

    const prof = Array.isArray(rr.profiles) ? rr.profiles[0] : rr.profiles;
    if (!prof?.email) return json({ error: "Applicant has no email" }, 400);
    const site = Deno.env.get("SITE_URL") ?? "";
    const approved = rr.status === "approved";
    const name = esc(prof.full_name || "there");
    const html = approved
      ? `<p>Hello ${name},</p><p>Your registration has been <b>approved</b>. You can now <a href="${site}/login.html">log in</a>.</p>`
      : `<p>Hello ${name},</p><p>Your registration was <b>not approved</b>.</p>${rr.reject_reason ? `<p>Reason: ${esc(rr.reject_reason)}</p>` : ""}`;

    // 3. Send through Resend.
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${Deno.env.get("RESEND_API_KEY")}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: Deno.env.get("EMAIL_FROM"), to: [prof.email],
        subject: approved ? "Your registration was approved" : "Update on your registration", html,
      }),
    });
    if (!res.ok) return json({ error: "Resend: " + (await res.text()) }, 502);

    await admin.from("registration_requests").update({ email_sent_at: new Date().toISOString() }).eq("user_id", user_id);
    return json({ ok: true });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});