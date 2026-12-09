# Deployment and final testing guide

## A. One-time Supabase setup (in this order)
1. SQL Editor: run `supabase/sql/01` through `05` in number order (each only once).
2. Run `06_security_tests.sql` (replace MEMBER_EMAIL first). Every row must show `passed = true`.
3. Optional: `07_optional_cron.sql` (needs the pg_cron extension enabled).

## B. Edge Functions (run in the project root folder)
```
npx supabase init                      # only if the folder has no supabase/config.toml yet. Accept the defaults.
npx supabase login
npx supabase link --project-ref YOUR-PROJECT-REF
npx supabase secrets set RESEND_API_KEY=re_xxx EMAIL_FROM=onboarding@resend.dev SITE_URL=https://YOUR-SITE.vercel.app

npx supabase functions deploy send-decision-email
npx supabase functions deploy send-notification-emails
npx supabase functions deploy qr-issue
npx supabase functions deploy qr-decide
npx supabase functions deploy qr-revoke
npx supabase functions deploy qr-redeem --no-verify-jwt
npx supabase functions deploy qr-poll   --no-verify-jwt
```
`qr-redeem` and `qr-poll` are used by a device that is not logged in yet, so they are public by design.
They are protected by the 256-bit one-time token and a secret that only the requesting device holds.

## C. Put the website on Vercel
1. Create a GitHub account and a new **private** repository. Upload this whole project (the `.gitignore` is included).
2. vercel.com > Add New > Project > import the repository.
3. **Root Directory: `web`**. Framework preset: Other. No build command. Deploy.
4. Open `web/js/config.js` and confirm it contains your Supabase URL and the anon (public) key. Never the service_role key.

## D. Point Supabase at your live site
- Authentication > URL Configuration: set **Site URL** to your Vercel address and add it to **Redirect URLs**.
- Update the secret: `npx supabase secrets set SITE_URL=https://YOUR-SITE.vercel.app`

## E. Email for real applicants
Resend only delivers to your own address until you verify a domain (Resend > Domains).
Then set `EMAIL_FROM` to an address on that domain, for example `Org Name <no-reply@yourdomain.com>`.

## F. Final acceptance test (do it on the live site, with two accounts and a phone)
1. Register > confirm email > pending page > admin approves > email arrives > dashboard opens.
2. Rejected and pending accounts cannot reach any protected page. Suspended accounts show Inactive on their public QR.
3. Role changes show up without re-registering. A member cannot open admin pages by typing the address.
4. Announcement > recipients get notifications. Task > submit > review > score/feedback appear. Overdue shows clearly.
5. Attendance + payments recorded. A correction keeps the original. CSV opens in Excel. Finances page follows the visibility setting.
6. Public QR scanned by a phone shows the right, current details.
7. Private QR: on a laptop open `/qr-login.html`, scan the phone's login QR with the laptop camera (or open the QR with the phone camera
   on another device). The phone shows an alert with a 4-digit code. Approve it: the laptop signs in.
   Then check that: denying works, waiting more than 2 minutes expires it, the same QR cannot be used twice, and "Revoke all" kills an unused QR.
8. Audit log shows all of the above. `06_security_tests.sql` still passes.

## G. Safety checklist before real members use it
- [ ] The service_role key and Resend key appear in no file you uploaded (only in `supabase secrets`).
- [ ] Your admin account has a strong, unique password.
- [ ] Supabase > Authentication > Providers > Email: "Confirm email" is ON.
- [ ] Supabase > Project Settings > Database > Backups: check what your plan includes. Export your data regularly.
- [ ] A second administrator exists, so you are never locked out.

## H. Common problems
| Symptom | Likely cause |
|---|---|
| Menu item missing | Permission/role not granted, or old cached JS: hard refresh |
| "permission denied" / empty lists | A SQL file was skipped or run out of order |
| Function error 404 | Function not deployed, or wrong project linked |
| Email says "domain not verified" | See section E |
| QR scan opens but nothing happens | Code older than 60 s: show a new one |