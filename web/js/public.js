// Helpers for public pages. Load AFTER auth.js.
function el(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text !== undefined) e.textContent = text; return e; }
function safeUrl(u) { return typeof u === 'string' && /^https:\/\//i.test(u) ? u : null; }
function fmtDate(d) { return d ? new Date(d).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' }) : ''; }

async function getOrg() {
  const o = { org_name: 'Our Organization', org_description: '' };
  const { data } = await sb.from('organization_settings').select('key,value').in('key', ['org_name', 'org_description']);
  (data || []).forEach(r => { o[r.key] = r.value; });
  return o;
}
function markActiveLinks(root) {
  const current = location.pathname;
  root.querySelectorAll('a[href]').forEach(a => {
    try { if (new URL(a.href, location.origin).pathname === current) a.classList.add('active'); } catch (_) {}
  });
}
async function renderNav() {
  const org = await getOrg();
  const { data: { session } } = await sb.auth.getSession();
  const h = el('header', 'site-header'), inn = el('div', 'in');
  const brand = el('a', 'brand', org.org_name || 'ZetaCore'); brand.href = '/index.html';
  inn.appendChild(brand);
  const links = [['Home', '/index.html'], ['About', '/about.html'], ['Blog', '/blog.html']];
  links.push(session ? ['Workspace', '/dashboard.html'] : ['Log in', '/login.html']);
  if (!session) links.push(['Join the community', '/register.html']);
  for (const [t, u] of links) { const a = el('a', '', t); a.href = u; inn.appendChild(a); }
  h.appendChild(inn);
  markActiveLinks(h);
  const target = document.getElementById('nav');
  if (target) target.replaceChildren(h);
  const f = document.getElementById('foot');
  if (f) f.textContent = '© ' + new Date().getFullYear() + ' ' + org.org_name + ' · Built by the community.';
  return org;
}
function postCard(p) {
  const a = el('a', 'post-card'); a.href = '/blog-post.html?slug=' + encodeURIComponent(p.slug);
  const img = safeUrl(p.cover_image_url);
  if (img) { const i = el('img'); i.src = img; i.alt = ''; i.loading = 'lazy'; a.appendChild(i); }
  const b = el('div', 'b');
  b.appendChild(el('h3', '', p.title));
  b.appendChild(el('div', 'muted', [p.author_name, fmtDate(p.published_at)].filter(Boolean).join(' · ')));
  a.appendChild(b); return a;
}
