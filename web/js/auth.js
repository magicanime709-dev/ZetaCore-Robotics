// Shared helpers. Load AFTER the supabase-js script and config.js.
const sb = supabase.createClient(APP_CONFIG.SUPABASE_URL, APP_CONFIG.SUPABASE_ANON_KEY);

async function getMyProfile() {
  const { data: { session } } = await sb.auth.getSession();
  if (!session) return null;
  const { data, error } = await sb.from('profiles').select('*').eq('id', session.user.id).single();
  return error ? null : data;
}
// Redirects are for UX only. Real protection is Row Level Security in the database.
async function requireApproved() {
  const p = await getMyProfile();
  if (!p) { location.href = '/login.html'; return null; }
  if (p.status !== 'approved') { location.href = '/pending.html'; return null; }
  return p;
}
async function hasPermission(key) {
  const { data } = await sb.rpc('has_permission', { p: key });
  return data === true;
}
async function requirePermission(key) {
  const p = await requireApproved();
  if (!p) return null;
  if (!(await hasPermission(key))) { location.href = '/dashboard.html'; return null; }
  return p;
}
async function signOut() { await sb.auth.signOut(); location.href = '/login.html'; }
function showMsg(el, text, isError) {
  el.textContent = text;
  el.className = 'msg show ' + (isError ? 'err' : 'good');
}