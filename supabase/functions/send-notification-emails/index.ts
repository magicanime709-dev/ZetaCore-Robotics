// Admin presses "Send pending notification emails". Emails only the notification types
// selected in Settings. Secrets needed: RESEND_API_KEY, EMAIL_FROM, SITE_URL (same as Phase 2).
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
import { admin, handle, json } from "../_shared/util.ts";

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

Deno.serve(handle(async (req) => {
  const caller = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
  });
  const { data: ok } = await caller.rpc("has_permission", { p: "settings.manage" });
  if (ok !== true) return json({ error: "Forbidden" }, 403);

  const a = admin();
  const { data: s } = await a.from("organization_settings").select("value").eq("key", "email_notification_types").maybeSingle();
  const types: string[] = Array.isArray(s?.value) ? s!.value : [];
  if (!types.length) return json({ sent: 0, failed: 0, remaining: 0, note: "No notification types selected in Settings." });

  const since = new Date(Date.now() - 3 * 86400_000).toISOString(); // never email old items
  const { data: rows } = await a.from("notifications").select("id,title,body,link,user_id")
    .is("emailed_at", null).in("type", types).gte("created_at", since).order("created_at").limit(40);
  const site = Deno.env.get("SITE_URL") ?? "";
  let sent = 0, failed = 0;
  for (const n of rows ?? []) {
    const { data: p } = await a.from("profiles").select("email,status").eq("id", n.user_id).single();
    if (p?.status !== "approved" || !p.email) { await a.from("notifications").update({ emailed_at: new Date().toISOString() }).eq("id", n.id); continue; }
    const html = `<p><b>${esc(n.title)}</b></p>${n.body ? `<p>${esc(n.body)}</p>` : ""}${n.link ? `<p><a href="${site}${n.link}">Open in the app</a></p>` : ""}`;
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${Deno.env.get("RESEND_API_KEY")}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: Deno.env.get("EMAIL_FROM"), to: [p.email], subject: n.title, html }),
    });
    if (r.ok) { sent++; await a.from("notifications").update({ emailed_at: new Date().toISOString() }).eq("id", n.id); } else failed++;
    await sleep(600); // stay under Resend's rate limit
  }
  const { count } = await a.from("notifications").select("id", { count: "exact", head: true })
    .is("emailed_at", null).in("type", types).gte("created_at", since);
  return json({ sent, failed, remaining: count ?? 0 });
}));