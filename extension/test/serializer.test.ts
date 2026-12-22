/**
 * Tests unitaires du serializer : `patchKdbx` re-lu par `parseKdbx`.
 *
 * Usage : npx tsx test/serializer.test.ts
 *
 * Fixture : test/fixture.mpvault (généré par `dart run tool/gen_test_vault.dart`
 * dans core/). Les patches canoniques sont les mêmes que ceux de
 * tool/gen_sealed_fixture.ts, vérifiés côté Dart par
 * core/test/ts_sealed_interop_test.dart.
 */

import * as fs from 'node:fs';
import * as path from 'node:path';
import { gzipSync } from 'node:zlib';
import { openEnvelope } from '../src/crypto/vault_open.js';
import {
  gzipDecompress,
  KdbxError,
  parseKdbx,
  type KdbxEntry,
} from '../src/kdbx/parser.js';
import { patchKdbx, type VaultPatch } from '../src/kdbx/serializer.js';

const PASSWORD = 'test-master-password';

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

function check(cond: boolean, msg: string): void {
  if (cond) ok(msg);
  else fail(msg);
}

function findEntry(entries: KdbxEntry[], title: string): KdbxEntry | undefined {
  return entries.find((e) => e.title === title);
}

async function main(): Promise<void> {
  const fixturePath = path.join(import.meta.dirname, 'fixture.mpvault');
  if (!fs.existsSync(fixturePath)) {
    console.error(`✗ fixture not found: ${fixturePath}`);
    console.error(
      '  generate it with: cd core && dart run tool/gen_test_vault.dart ' +
        '../extension/test/fixture.mpvault',
    );
    process.exit(1);
  }

  const bytes = new Uint8Array(fs.readFileSync(fixturePath));
  const { innerKdbx, kdfKey } = await openEnvelope(bytes, PASSWORD);

  const parsed = await parseKdbx(innerKdbx, kdfKey);
  const example = findEntry(parsed.entries, 'Example');
  if (!example?.uuid) {
    console.error("✗ l'entrée « Example » (avec uuid) est introuvable");
    process.exit(1);
  }

  // 1. Round-trip sans patch : le re-scellage seul préserve tout.
  console.log('→ no-op patch round-trip...');
  {
    const out = await patchKdbx(innerKdbx, kdfKey, []);
    const reparsed = await parseKdbx(out, kdfKey);
    check(reparsed.entries.length === 3, '3 entrées conservées');
    const ex = findEntry(reparsed.entries, 'Example');
    check(
      ex?.password === 'P@ssw0rd!Example' &&
        ex?.username === 'alice@example.com' &&
        ex?.url === 'https://example.com/login',
      'Example intact (ProtectedString re-chiffrés correctement)',
    );
    check(
      findEntry(reparsed.entries, 'Carte bleue')?.password === '123',
      'Carte bleue intacte',
    );
  }

  // 2. set-credentials : mot de passe + utilisateur + titre remplacés, URL non.
  console.log('→ set-credentials...');
  {
    const out = await patchKdbx(innerKdbx, kdfKey, [
      {
        op: 'set-credentials',
        uuid: example.uuid,
        password: 'Nouveau-Mot-De-Passe!42',
        username: 'alice+patched@example.com',
        title: 'Example (renommé)',
      },
    ]);
    const reparsed = await parseKdbx(out, kdfKey);
    const ex = findEntry(reparsed.entries, 'Example (renommé)');
    check(ex?.title === 'Example (renommé)', 'nouveau titre');
    check(ex?.password === 'Nouveau-Mot-De-Passe!42', 'nouveau mot de passe');
    check(
      ex?.username === 'alice+patched@example.com',
      'nouvel utilisateur',
    );
    check(ex?.url === 'https://example.com/login', 'URL inchangée');
    check(reparsed.entries.length === 3, 'aucune entrée ajoutée');
  }

  // 3. add-login : entrée créée dans le groupe racine.
  console.log('→ add-login...');
  {
    const out = await patchKdbx(innerKdbx, kdfKey, [
      {
        op: 'add-login',
        title: 'Nouvelle entrée',
        username: 'neo',
        password: 'wake-up',
        url: 'https://matrix.org',
      },
    ]);
    const reparsed = await parseKdbx(out, kdfKey);
    check(reparsed.entries.length === 4, '4 entrées après ajout');
    const added = findEntry(reparsed.entries, 'Nouvelle entrée');
    check(added?.username === 'neo', 'utilisateur de la nouvelle entrée');
    check(added?.password === 'wake-up', 'mot de passe de la nouvelle entrée');
    check(added?.url === 'https://matrix.org', 'URL de la nouvelle entrée');
    check(added?.entryType === 'web', "type d'entrée « web »");
    check(!!added?.uuid && added.uuid.length > 0, 'uuid générée');
  }

  // 4. add-login sans URL : pas de nœud URL.
  console.log('→ add-login sans url...');
  {
    const out = await patchKdbx(innerKdbx, kdfKey, [
      { op: 'add-login', title: 'Sans URL', username: 'u', password: 'p' },
    ]);
    const reparsed = await parseKdbx(out, kdfKey);
    const added = findEntry(reparsed.entries, 'Sans URL');
    check(added !== undefined && added.url === '', 'url vide');
  }

  // 5. Unicode + espaces en début/fin dans un mot de passe protégé.
  console.log('→ mot de passe unicode et spatialement délimité...');
  {
    const tricky = ' páss🔒 spaced ';
    const out = await patchKdbx(innerKdbx, kdfKey, [
      { op: 'set-credentials', uuid: example.uuid, password: tricky },
    ]);
    const reparsed = await parseKdbx(out, kdfKey);
    const ex = findEntry(reparsed.entries, 'Example');
    check(ex?.password === tricky, 'unicode + espaces préservés');
  }

  // 5bis. Retours chariot dans un mot de passe protégé : le XML DOM normalise
  // CR / CRLF en LF à la lecture — mais le mot de passe n'est jamais sérialisé
  // en clair (rechiffré en base64 avant écriture), donc il doit survivre tel
  // quel. Régression : un CR non protégé serait corrompu silencieusement.
  console.log('→ mot de passe avec retours chariot...');
  {
    const cr = 'p\rass\r\nw0rd\n\r';
    const out = await patchKdbx(innerKdbx, kdfKey, [
      { op: 'set-credentials', uuid: example.uuid, password: cr },
    ]);
    const reparsed = await parseKdbx(out, kdfKey);
    const ex = findEntry(reparsed.entries, 'Example');
    check(ex?.password === cr, 'CR / CRLF / LF préservés dans le mot de passe');
  }

  // 6. Les deux patches ensemble (chemin syncPush).
  console.log('→ patches combinés...');
  {
    const patches: VaultPatch[] = [
      {
        op: 'set-credentials',
        uuid: example.uuid,
        password: 'P@ssw0rd!Patched',
      },
      { op: 'add-login', title: 'Ajoutée', username: 'neo', password: 'w' },
    ];
    const out = await patchKdbx(innerKdbx, kdfKey, patches);
    const reparsed = await parseKdbx(out, kdfKey);
    check(reparsed.entries.length === 4, '4 entrées');
    check(
      findEntry(reparsed.entries, 'Example')?.password === 'P@ssw0rd!Patched',
      'Example patchée',
    );
    check(
      findEntry(reparsed.entries, 'Ajoutée')?.username === 'neo',
      'entrée ajoutée',
    );
  }

  // 7. Erreurs.
  console.log('→ erreurs...');
  {
    // Clé transformée erronée → HMAC de l'en-tête invalide.
    try {
      await patchKdbx(innerKdbx, new Uint8Array(32), []);
      fail('clé erronée acceptée');
    } catch (e) {
      check(
        e instanceof KdbxError && /HMAC/.test((e as Error).message),
        `clé erronée rejetée : ${(e as Error).message}`,
      );
    }
    // UUID inexistant.
    try {
      await patchKdbx(innerKdbx, kdfKey, [
        { op: 'set-credentials', uuid: 'inexistant', password: 'x' },
      ]);
      fail('uuid inexistant acceptée');
    } catch (e) {
      check(
        e instanceof KdbxError && /UUID/.test((e as Error).message),
        `uuid inexistant rejetée : ${(e as Error).message}`,
      );
    }
    // Entrée sans uuid (le parser renvoie '' si le nœud manque) — on ne peut
    // pas la cibler : un uuid vide ne matche aucune entrée réelle.
    try {
      await patchKdbx(innerKdbx, kdfKey, [
        { op: 'set-credentials', uuid: '', password: 'x' },
      ]);
      fail('uuid vide acceptée');
    } catch (e) {
      check(e instanceof KdbxError, 'uuid vide rejetée');
    }
  }

  // ── garde-fou gzip bomb : décompression plafonnée à 64 Mio ─────────────
  console.log('→ gzip bomb...');
  {
    // 70 Mio de zéros → quelques dizaines de Ko compressés : sans plafond,
    // la décompression épuiserait la mémoire du service worker.
    const bomb = new Uint8Array(gzipSync(Buffer.alloc(70 * 1024 * 1024)));
    try {
      await gzipDecompress(bomb);
      fail('gzip bomb acceptée (pas de plafond)');
    } catch (e) {
      check(
        e instanceof KdbxError && /too large/.test((e as Error).message),
        `gzip bomb rejetée : ${(e as Error).message}`,
      );
    }
    // Une décompression légitime passe toujours.
    const small = new Uint8Array(gzipSync(Buffer.from('hello kdbx')));
    const out = await gzipDecompress(small);
    check(
      Buffer.from(out).toString('utf8') === 'hello kdbx',
      'décompression légitime inchangée',
    );
  }

  if (failures > 0) {
    console.error(`\n✗ ${failures} failure(s)`);
    process.exit(1);
  }
  console.log('\n✓ serializer OK — patchKdbx round-trip via parseKdbx');
}

main().catch((e) => {
  console.error('✗ unexpected error:', e);
  process.exit(1);
});