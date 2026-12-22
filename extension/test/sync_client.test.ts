/**
 * Test of the sync client (`src/sync/sync_client.ts`): login + pull against a
 * mocked `fetch` (no real network).
 *
 * Covers: login (success, 401), pull (success, 404, 401), logout (DELETE,
 * 401 tolerated), isReachable (reachable / unreachable), URL normalisation,
 * auth headers.
 *
 * Usage: npx tsx test/sync_client.test.ts
 */

import {
  SyncClient,
} from '../src/sync/sync_client.js';
import {
  SyncAuthError,
  SyncLockedError,
  SyncNetworkError,
} from '../src/sync/types.js';

let failures = 0;
function check(name: string, ok: boolean, detail = ''): void {
  if (ok) console.log(`  ✓ ${name}`);
  else {
    console.error(`  ✗ ${name}${detail ? ` — ${detail}` : ''}`);
    failures++;
  }
}

/** Builds a mocked `Response` (status + JSON body). */
function jsonResponse(status: number, body: unknown): Response {
  return {
    status,
    ok: status >= 200 && status < 300,
    text: async () => JSON.stringify(body),
  } as unknown as Response;
}

/**
 * Mocked `fetch`: records the calls and returns the programmed response.
 * `fail` makes the network fail (thrown error).
 */
function mockFetch(
  responder: (url: string, init?: RequestInit) => Response | Promise<Response>,
  fail = false,
) {
  const calls: Array<{ url: string; init?: RequestInit }> = [];
  const fn = (url: string, init?: RequestInit): Promise<Response> => {
    calls.push({ url, init });
    if (fail) return Promise.reject(new Error('network down'));
    return Promise.resolve(responder(url, init));
  };
  return { fn, calls };
}

async function main(): Promise<void> {
  // ── login: success ─────────────────────────────────────────────────────
  console.log('login :');
  {
    const m = mockFetch(() => jsonResponse(200, { token: 'tok-123' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const token = await client.login('me@example.com', 'pw');
    check('returns the token', token === 'tok-123', token);
    check('POST /api/login', m.calls[0]?.url === 'https://vault.example.com/api/login', m.calls[0]?.url);
    const body = JSON.parse(m.calls[0]!.init!.body as string);
    check('body {email,password}', body.email === 'me@example.com' && body.password === 'pw', JSON.stringify(body));
    check('no auth header on login', !m.calls[0]!.init!.headers || !(m.calls[0]!.init!.headers as Record<string, string>).authorization);
  }

  // ── login: URL with a trailing slash normalised ────────────────────────
  {
    const m = mockFetch(() => jsonResponse(200, { token: 't' }));
    const client = new SyncClient('https://vault.example.com/', { fetch: m.fn });
    await client.login('a@b.c', 'pw');
    check('normalised URL (no trailing /)', m.calls[0]?.url === 'https://vault.example.com/api/login', m.calls[0]?.url);
  }

  // ── login: 401 → SyncAuthError ─────────────────────────────────────────
  {
    const m = mockFetch(() => jsonResponse(401, { error: 'bad credentials' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.login('a@b.c', 'wrong');
    } catch (e) {
      threw = e;
    }
    check('401 → SyncAuthError', threw instanceof SyncAuthError, String(threw));
    check('server message propagated', (threw as Error).message === 'bad credentials', (threw as Error).message);
  }

  // ── pull: success ──────────────────────────────────────────────────────
  console.log('pull :');
  {
    const blob = 'QUJD'; // base64
    const m = mockFetch(() =>
      jsonResponse(200, { blob, version: 7, timestamp: 123, checksum: 'abc' }),
    );
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const meta = await client.pull('tok-123');
    check('returns the blob', meta?.blob === blob, JSON.stringify(meta));
    check('version/timestamp/checksum', meta?.version === 7 && meta?.timestamp === 123 && meta?.checksum === 'abc');
    check('GET /api/vault', m.calls[0]?.url === 'https://vault.example.com/api/vault', m.calls[0]?.url);
    check('Bearer header present', (m.calls[0]!.init!.headers as Record<string, string>).authorization === 'Bearer tok-123');
  }

  // ── pull: 404 → null (no vault) ────────────────────────────────────────
  {
    const m = mockFetch(() => jsonResponse(404, { error: 'no vault' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const meta = await client.pull('tok-123');
    check('404 → null', meta === null, JSON.stringify(meta));
  }

  // ── pull: 401 → SyncAuthError (stale token) ────────────────────────────
  {
    const m = mockFetch(() => jsonResponse(401, { error: 'invalid token' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.pull('expired');
    } catch (e) {
      threw = e;
    }
    check('401 → SyncAuthError', threw instanceof SyncAuthError, String(threw));
  }

  // ── logout: DELETE api/session with the bearer token ───────────────────
  console.log('logout :');
  {
    const m = mockFetch(() => jsonResponse(200, { revoked: true }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    await client.logout('tok-123');
    const call = m.calls.at(-1);
    const headers = (call?.init?.headers ?? {}) as Record<string, string>;
    check('DELETE /api/session', call?.init?.method === 'DELETE' && call.url.endsWith('/api/session'));
    check('bearer token sent', headers.authorization === 'Bearer tok-123');
  }
  {
    // Un jeton déjà refusé est tenu pour révoqué : pas d'erreur à la déconnexion.
    const m = mockFetch(() => jsonResponse(401, { error: 'unauthorized' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.logout('expired');
    } catch (e) {
      threw = e;
    }
    check('401 → already revoked (no throw)', threw === null, String(threw));
  }

  // ── isReachable: reachable / unreachable ───────────────────────────────
  console.log('isReachable :');
  {
    const m = mockFetch(() => jsonResponse(404, {}));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    check('any HTTP response = reachable', (await client.isReachable()) === true);
  }
  {
    const m = mockFetch(() => jsonResponse(200, {}), true); // fail = network down
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    check('network error = unreachable', (await client.isReachable()) === false);
  }

  // ── network error → SyncNetworkError ───────────────────────────────────
  console.log('network:');
  {
    const m = mockFetch(() => jsonResponse(200, {}), true);
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.login('a@b.c', 'pw');
    } catch (e) {
      threw = e;
    }
    check('network down → SyncNetworkError', threw instanceof SyncNetworkError, String(threw));
  }

  // ── corps coupé en cours de lecture → SyncNetworkError aussi ───────────
  // (la connexion tombe APRÈS les en-têtes : `res.text()` rejette — cela
  // doit rester une erreur réseau, seule à autoriser le repli hors-ligne)
  {
    const broken = {
      status: 200,
      ok: true,
      text: () => Promise.reject(new Error('connection reset mid-body')),
    } as unknown as Response;
    const m = mockFetch(() => broken);
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.pull('tok');
    } catch (e) {
      threw = e;
    }
    check('body read failure → SyncNetworkError', threw instanceof SyncNetworkError, String(threw));
  }

  // ── server URL: https mandatory (http localhost tolerated) ─────────────
  console.log('server URL:');
  {
    const m = mockFetch(() => jsonResponse(200, { token: 't' }));
    const refused = (url: string): boolean => {
      try {
        new SyncClient(url, { fetch: m.fn });
        return false;
      } catch {
        return true;
      }
    };
    check('https accepted', !refused('https://vault.example.com'));
    check('https with trailing slash accepted', !refused('https://vault.example.com/'));
    check('remote http refused', refused('http://vault.example.com'));
    check('http localhost tolerated (dev)', !refused('http://localhost:8888'));
    check('http 127.0.0.1 tolerated (dev)', !refused('http://127.0.0.1:8888'));
    check('invalid URL refused', refused('not a url'));
    check('ftp refused', refused('ftp://vault.example.com'));
    // The server password never leaves on a refused URL.
    check('no fetch on a refused URL', m.calls.length === 0);
  }

  // ── lock: success returns the expiry ────────────────────────────
  console.log('vault lock :');
  {
    const m = mockFetch(() => jsonResponse(200, { expires_at: 999 }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const exp = await client.lock('tok-123');
    check('lock → expires_at', exp === 999, String(exp));
    check('POST /api/vault/lock', m.calls[0]?.init?.method === 'POST' && m.calls[0]?.url === 'https://vault.example.com/api/vault/lock', m.calls[0]?.url);
    check('Bearer header present', (m.calls[0]!.init!.headers as Record<string, string>).authorization === 'Bearer tok-123');
  }

  // ── lock: 423 → SyncLockedError with holder label + expiry ───────
  {
    const m = mockFetch(() =>
      jsonResponse(423, { error: 'vault locked by device X', locked_by: 'device X', expires_at: 1234 }),
    );
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.lock('tok-123');
    } catch (e) {
      threw = e;
    }
    check('423 → SyncLockedError', threw instanceof SyncLockedError, String(threw));
    const le = threw as SyncLockedError;
    check('lockedBy propagated', le.lockedBy === 'device X', le.lockedBy);
    check('expiresAt propagated', le.expiresAt === 1234, String(le.expiresAt));
  }

  // ── unlock: DELETE, 401 tolerated, idempotent ───────────────────
  {
    const m = mockFetch(() => jsonResponse(200, { unlocked: true }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    await client.unlock('tok-123');
    const call = m.calls.at(-1);
    check('DELETE /api/vault/lock', call?.init?.method === 'DELETE' && call.url.endsWith('/api/vault/lock'), call?.url);
    check('Bearer header present', (call?.init!.headers as Record<string, string>).authorization === 'Bearer tok-123');
  }
  {
    // Unlock when the lock is already gone (or token stale) must not throw.
    const m = mockFetch(() => jsonResponse(401, { error: 'unauthorized' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.unlock('expired');
    } catch (e) {
      threw = e;
    }
    check('unlock 401 tolerated (idempotent)', threw === null, String(threw));
  }

  // ── push: success returns the stored result ─────────────────────
  {
    const m = mockFetch(() =>
      jsonResponse(200, { stored: true, version: 8, timestamp: 555, checksum: 'def' }),
    );
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const res = await client.push('tok-123', 'QUJD', 8, 'def');
    check('push → stored/version/timestamp/checksum', res.stored && res.version === 8 && res.timestamp === 555 && res.checksum === 'def', JSON.stringify(res));
    const call = m.calls.at(-1);
    check('PUT /api/vault', call?.init?.method === 'PUT' && call.url.endsWith('/api/vault'), call?.url);
    const body = JSON.parse(call!.init!.body as string);
    check('body {blob,version,checksum}', body.blob === 'QUJD' && body.version === 8 && body.checksum === 'def', JSON.stringify(body));
  }

  // ── push: 423 → SyncLockedError ─────────────────────────────────
  {
    const m = mockFetch(() =>
      jsonResponse(423, { error: 'locked', locked_by: 'phone', expires_at: 0 }),
    );
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.push('tok-123', 'QUJD', 8, 'def');
    } catch (e) {
      threw = e;
    }
    check('push 423 → SyncLockedError', threw instanceof SyncLockedError, String(threw));
    check('lockedBy propagated on push', (threw as SyncLockedError).lockedBy === 'phone');
  }

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('\n✓ sync_client: login/pull/lock/push OK');
}

void main();
