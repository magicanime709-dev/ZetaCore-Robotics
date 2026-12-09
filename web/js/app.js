
// Shared helpers for logged-in pages. Load AFTER auth.js.
function byId(i) { return document.getElementById(i); }
function mk(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text !== undefined) e.textContent = text; return e; }
function fmtDT(d) { return d ? new Date(d).toLocaleString() : ''; }
async function myPerms() { const { data } = await sb.rpc('my_permissions'); return data || []; }
// Menu items appear ONLY if the database says the user holds that permission.
async function renderAppNav() {
  const box = byId('appnav'); if (!box) return;
  const { data: { session } } = await sb.auth.getSession(); if (!session) return;
  const perms = await myPerms();
  const items = [['Dashboard', '/dashboard.html', null], ['My tasks', '/tasks/my-tasks.html', null], ['Finances', '/finance.html', null], ['My attendance', '/attendance.html', null],
    ['Cashier', '/cashier/cashier.html', ['attendance.manage', 'finance.manage']], ['Task manager', '/tasks/manage.html', ['tasks.manage', 'tasks.review']], ['Announcements', '/announcer/announcements.html', 'announcements.manage'],
    ['Blog', '/admin/blog.html', 'blog.manage'], ['Users', '/admin/users.html', 'users.view'],
    ['Registrations', '/admin/registrations.html', 'users.approve'], ['Settings', '/admin/settings.html', 'settings.manage'],
    ['Audit log', '/admin/audit.html', 'audit.view'], ['Public site', '/index.html', null]];
  const h = mk('header', 'site-header'), inn = mk('div', 'in');
  inn.appendChild(mk('strong', 'brand', 'Workspace'));
  for (const [t, u, p] of items) if (!p || [].concat(p).some(x => perms.includes(x))) { const a = mk('a', '', t); a.href = u; inn.appendChild(a); }
  const out = mk('a', '', 'Log out'); out.href = '#'; out.onclick = (e) => { e.preventDefault(); signOut(); }; inn.appendChild(out);
  h.appendChild(inn); box.replaceChildren(h);
}
async function signedUrl(path, bucket) {
  const { data } = await sb.storage.from(bucket || 'announcement-files').createSignedUrl(path, 300);
  return data ? data.signedUrl : null;
}
async function openFile(path, bucket) { const u = await signedUrl(path, bucket); if (u) window.open(u, '_blank', 'noopener'); }
renderAppNav();