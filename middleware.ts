import { NextRequest, NextResponse } from 'next/server';
import { getIronSession } from 'iron-session';
import { sessionOptions, SessionData } from '@/lib/session';

const PUBLIC_PATHS = ['/login', '/api/auth/login', '/api/auth/session', '/api/auth/logout'];

// Behind a tunnel/proxy req.url is the internal http://localhost:<port>
// address, which would send visitors nowhere; use the address they actually
// opened (forwarded by the proxy / tunnel) when it's available.
function publicOrigin(req: NextRequest): string {
  const first = (v: string | null) => v?.split(',')[0].trim() || null;
  const host = first(req.headers.get('x-forwarded-host')) ?? first(req.headers.get('host'));
  if (!host) return req.url;
  const proto = first(req.headers.get('x-forwarded-proto')) ?? (host.startsWith('localhost') || host.startsWith('127.') ? 'http' : 'https');
  return `${proto}://${host}`;
}

export async function middleware(req: NextRequest) {
  const { pathname } = req.nextUrl;

  if (PUBLIC_PATHS.some((p) => pathname.startsWith(p))) {
    return NextResponse.next();
  }

  if (pathname.startsWith('/api/')) {
    return NextResponse.next();
  }

  const res = NextResponse.next();
  const session = await getIronSession<SessionData>(req, res, sessionOptions);
  if (!session.isLoggedIn || !session.userId) {
    return NextResponse.redirect(new URL('/login', publicOrigin(req)));
  }

  return res;
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico).*)'],
};
