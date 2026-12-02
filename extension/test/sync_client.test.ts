/**
 * Test du client de synchronisation (`src/sync/sync_client.ts`) : login + pull
 * contre un `fetch` simulé (aucun réseau réel).
 *
 * Couvre : login (succès, 401), pull (succès, 404, 401), isReachable
 * (joignable / injoignable), normalisation de l'URL, en-têtes d'auth.
 *
 * Usage : npx tsx test/sync_client.test.ts
 */

import {
  SyncClient,
} from '../src/sync/sync_client.js';
import {
  SyncAuthError,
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

/** Fabrique une `Response` simulée (status + corps JSON). */
function jsonResponse(status: number, body: unknown): Response {
  return {
    status,
    ok: status >= 200 && status < 300,
    text: async () => JSON.stringify(body),
  } as unknown as Response;
}

/**
 * `fetch` simulé : enregistre les appels et renvoie la réponse programmée.
 * `fail` fait échouer le réseau (erreur jetée).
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
  // ── login : succès ─────────────────────────────────────────────────────
  console.log('login :');
  {
    const m = mockFetch(() => jsonResponse(200, { token: 'tok-123' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const token = await client.login('moi@example.com', 'pw');
    check('renvoie le jeton', token === 'tok-123', token);
    check('POST /api/login', m.calls[0]?.url === 'https://vault.example.com/api/login', m.calls[0]?.url);
    const body = JSON.parse(m.calls[0]!.init!.body as string);
    check('corps {email,password}', body.email === 'moi@example.com' && body.password === 'pw', JSON.stringify(body));
    check('pas d\'en-tête auth au login', !m.calls[0]!.init!.headers || !(m.calls[0]!.init!.headers as Record<string, string>).authorization);
  }

  // ── login : URL avec slash final normalisée ────────────────────────────
  {
    const m = mockFetch(() => jsonResponse(200, { token: 't' }));
    const client = new SyncClient('https://vault.example.com/', { fetch: m.fn });
    await client.login('a@b.c', 'pw');
    check('URL normalisée (pas de / final)', m.calls[0]?.url === 'https://vault.example.com/api/login', m.calls[0]?.url);
  }

  // ── login : 401 → SyncAuthError ────────────────────────────────────────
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
    check('message du serveur propagé', (threw as Error).message === 'bad credentials', (threw as Error).message);
  }

  // ── pull : succès ──────────────────────────────────────────────────────
  console.log('pull :');
  {
    const blob = 'QUJD'; // base64
    const m = mockFetch(() =>
      jsonResponse(200, { blob, version: 7, timestamp: 123, checksum: 'abc' }),
    );
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const meta = await client.pull('tok-123');
    check('renvoie le blob', meta?.blob === blob, JSON.stringify(meta));
    check('version/timestamp/checksum', meta?.version === 7 && meta?.timestamp === 123 && meta?.checksum === 'abc');
    check('GET /api/vault', m.calls[0]?.url === 'https://vault.example.com/api/vault', m.calls[0]?.url);
    check('en-tête Bearer présent', (m.calls[0]!.init!.headers as Record<string, string>).authorization === 'Bearer tok-123');
  }

  // ── pull : 404 → null (pas de coffre) ──────────────────────────────────
  {
    const m = mockFetch(() => jsonResponse(404, { error: 'no vault' }));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    const meta = await client.pull('tok-123');
    check('404 → null', meta === null, JSON.stringify(meta));
  }

  // ── pull : 401 → SyncAuthError (jeton périmé) ──────────────────────────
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

  // ── isReachable : joignable / injoignable ──────────────────────────────
  console.log('isReachable :');
  {
    const m = mockFetch(() => jsonResponse(404, {}));
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    check('toute réponse HTTP = joignable', (await client.isReachable()) === true);
  }
  {
    const m = mockFetch(() => jsonResponse(200, {}), true); // fail = réseau coupé
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    check('erreur réseau = injoignable', (await client.isReachable()) === false);
  }

  // ── erreur réseau → SyncNetworkError ───────────────────────────────────
  console.log('réseau :');
  {
    const m = mockFetch(() => jsonResponse(200, {}), true);
    const client = new SyncClient('https://vault.example.com', { fetch: m.fn });
    let threw: unknown = null;
    try {
      await client.login('a@b.c', 'pw');
    } catch (e) {
      threw = e;
    }
    check('réseau coupé → SyncNetworkError', threw instanceof SyncNetworkError, String(threw));
  }

  // ── URL du serveur : https obligatoire (http localhost toléré) ─────────
  console.log('URL du serveur :');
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
    check('https accepté', !refused('https://vault.example.com'));
    check('https avec slash final accepté', !refused('https://vault.example.com/'));
    check('http distant refusé', refused('http://vault.example.com'));
    check('http localhost toléré (dev)', !refused('http://localhost:8888'));
    check('http 127.0.0.1 toléré (dev)', !refused('http://127.0.0.1:8888'));
    check('URL invalide refusée', refused('pas une url'));
    check('ftp refusé', refused('ftp://vault.example.com'));
    // Le mot de passe serveur ne part jamais sur une URL refusée.
    check('aucun fetch sur URL refusée', m.calls.length === 0);
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ sync_client : login/pull OK');
}

void main();
