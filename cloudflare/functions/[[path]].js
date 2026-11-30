// https://feeds-ledger.pages.dev -- the fixed public address of Feeds Ledger.
// Every request is passed through to the host PC's app via the Cloudflare
// Quick Tunnel it's running right now. The tunnel's address changes whenever
// the host restarts; installer/quick-tunnel.ps1 on the host saves the current
// one in the LINKS KV store (key "url"), so this address never changes for
// visitors. When the host is off, visitors get an "offline" page.
//
// Deployed with: installer/setup-domain.ps1

const OFFLINE_PAGE = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Feeds Ledger</title>
<meta http-equiv="refresh" content="30">
<style>
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #f0fdf4; color: #14532d;
         font: 15px/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; padding: 16px; box-sizing: border-box; }
  .card { max-width: 420px; text-align: center; }
  .logo { display: inline-grid; place-items: center; width: 64px; height: 64px; border-radius: 14px;
          background: #166534; color: #fff; font-weight: 800; font-size: 24px; }
  h1 { font-size: 22px; margin: 16px 0 8px; }
  p { margin: 0 0 8px; color: #166534; }
  @media (prefers-color-scheme: dark) { body { background: #052e16; color: #dcfce7; } p { color: #86efac; } }
</style></head>
<body><div class="card">
  <div class="logo">FL</div>
  <h1>Feeds Ledger is offline</h1>
  <p>The PC that hosts the app is turned off or restarting.</p>
  <p>This page checks again every 30 seconds.</p>
</div></body></html>`;

function offline() {
  return new Response(OFFLINE_PAGE, {
    status: 503,
    headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', 'retry-after': '30' },
  });
}

// The host PC reports its new tunnel link here (installer/quick-tunnel.ps1):
//   POST /__host/link   Authorization: Bearer <LINK_SECRET>   {"url": "https://x.trycloudflare.com"}
// LINK_SECRET is a Pages secret (set by installer/setup-domain.ps1) and is in
// the encrypted .env.enc, so a host PC needs no Cloudflare login or API token.
const LINK_PATH = '/__host/link';
// (api.trycloudflare.com is Cloudflare's own API, never a tunnel.)
const TUNNEL_URL = /^https:\/\/(?!api\.)[a-z0-9-]+\.trycloudflare\.com$/;

function sameSecret(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function updateLink(request, env) {
  const auth = request.headers.get('authorization') || '';
  const given = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  const secret = (env.LINK_SECRET || '').trim(); // set via stdin, may carry a line break
  if (request.method !== 'POST' || secret.length < 32 || !sameSecret(given, secret)) {
    return new Response('Not found', { status: 404 });
  }
  let url;
  try {
    url = String((await request.json()).url || '').trim().replace(/\/+$/, '');
  } catch {
    url = '';
  }
  // Only ever forward to a Cloudflare quick tunnel, even if the secret leaks.
  if (!TUNNEL_URL.test(url)) return new Response('Bad tunnel URL', { status: 400 });
  await env.LINKS.put('url', url);
  return new Response(null, { status: 204 });
}

export async function onRequest({ request, env }) {
  if (new URL(request.url).pathname === LINK_PATH) return updateLink(request, env);

  const target = (await env.LINKS.get('url', { cacheTtl: 30 }))?.trim();
  if (!target) return offline();

  const incoming = new URL(request.url);
  const tunnelOrigin = new URL(target).origin;
  const dest = new URL(incoming.pathname + incoming.search, tunnelOrigin);
  const headers = new Headers(request.headers);
  headers.delete('host');
  headers.set('x-forwarded-host', incoming.host);
  headers.set('x-forwarded-proto', 'https');

  let res;
  try {
    res = await fetch(dest, {
      method: request.method,
      headers,
      body: ['GET', 'HEAD'].includes(request.method) ? undefined : request.body,
      redirect: 'manual',
    });
  } catch {
    return offline();
  }
  // Tunnel down (host off / restarting): Cloudflare itself answers 530, or
  // 502 when the tunnel is up but the app behind it isn't.
  if (res.status === 530 || (res.status === 502 && res.headers.get('server') === 'cloudflare')) {
    return offline();
  }

  // Redirects that point at the tunnel or the host's internal address
  // (http://localhost:3100) -> this address.
  const out = new Headers(res.headers);
  const location = out.get('location');
  if (location) {
    try {
      const l = new URL(location, tunnelOrigin);
      if (l.origin === tunnelOrigin || ['localhost', '127.0.0.1', '[::1]'].includes(l.hostname)) {
        out.set('location', incoming.origin + l.pathname + l.search + l.hash);
      }
    } catch {
      /* leave unparseable Location alone */
    }
  }
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers: out });
}
