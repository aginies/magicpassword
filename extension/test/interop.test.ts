/**
 * Test d'interop extension : ouvre un coffre généré par Dart.
 *
 * Vérifie que la chaîne complète fonctionne :
 *   enveloppe (MPQ1) → KDF (Argon2d) → KEM (ML-KEM-768 + X25519)
 *   → AES-256-GCM → KDBX4 (header + HMAC + AES-CBC + gzip + XML).
 *
 * Usage : npx tsx test/interop.test.ts [chemin.mpvault]
 *
 * Le fixture par défaut est test/fixture.mpvault (généré par
 * `dart run tool/gen_test_vault.dart` dans core/).
 */

import * as fs from 'node:fs';
import * as path from 'node:path';
// Setup Node pour argon2-browser (doit être importé avant vault_open).
import './argon2-setup.js';
import { openEnvelope } from '../src/crypto/vault_open.js';
import { parseKdbx } from '../src/kdbx/parser.js';

const PASSWORD = 'test-master-password';

interface ExpectedEntry {
  title: string;
  username: string;
  password: string;
  url: string;
}

const EXPECTED: ExpectedEntry[] = [
  {
    title: 'Example',
    username: 'alice@example.com',
    password: 'P@ssw0rd!Example',
    url: 'https://example.com/login',
  },
  {
    title: 'GitHub',
    username: 'agines',
    password: 'gh-token-12345',
    url: 'https://github.com',
  },
  {
    title: 'Carte bleue',
    username: '1234 5678 9012 3456',
    password: '123',
    url: '',
  },
];

async function main() {
  const fixturePath =
    process.argv[2] ?? path.join(import.meta.dirname, 'fixture.mpvault');

  if (!fs.existsSync(fixturePath)) {
    console.error(`✗ fixture introuvable : ${fixturePath}`);
    console.error(
      '  génère-le avec : dart run tool/gen_test_vault.dart ' +
        `${path.relative(process.cwd(), fixturePath)}`,
    );
    process.exit(1);
  }

  const bytes = new Uint8Array(fs.readFileSync(fixturePath));
  console.log(`✓ fixture lu : ${fixturePath} (${bytes.length} o)`);

  // 1. Ouvre l'enveloppe.
  console.log('→ ouverture de l\'enveloppe (KDF + KEM + AES-GCM)...');
  const t0 = performance.now();
  const { kdfKey, innerKdbx } = await openEnvelope(bytes, PASSWORD);
  const t1 = performance.now();
  console.log(`  ✓ enveloppe ouverte en ${Math.round(t1 - t0)} ms`);
  console.log(`  clé KDF : ${Buffer.from(kdfKey).toString('hex').slice(0, 16)}...`);
  console.log(`  KDBX4 : ${innerKdbx.length} o`);

  // 2. Parse le KDBX4.
  console.log('→ parsing du KDBX4 (header + HMAC + déchiffrement + XML)...');
  const t2 = performance.now();
  const parsed = await parseKdbx(innerKdbx, kdfKey);
  const t3 = performance.now();
  console.log(`  ✓ KDBX4 parsé en ${Math.round(t3 - t2)} ms`);
  console.log(`  nom : ${parsed.name}`);
  console.log(`  entrées : ${parsed.entries.length}`);

  // 3. Vérifie les entrées.
  let failures = 0;
  for (const expected of EXPECTED) {
    const found = parsed.entries.find((e) => e.title === expected.title);
    if (!found) {
      console.error(`  ✗ entrée manquante : ${expected.title}`);
      failures++;
      continue;
    }
    const checks: [string, string, string][] = [
      ['username', expected.username, found.username],
      ['password', expected.password, found.password],
      ['url', expected.url, found.url],
    ];
    for (const [field, exp, act] of checks) {
      if (exp !== act) {
        console.error(
          `  ✗ ${expected.title}.${field} : attendu "${exp}", obtenu "${act}"`,
        );
        failures++;
      }
    }
    if (found.username === expected.username && found.password === expected.password) {
      console.log(
        `  ✓ ${expected.title} : ${found.username} / ${found.password.slice(0, 4)}***`,
      );
    }
  }

  // 4. Vérifie le mauvais mot de passe.
  console.log('→ vérification du rejet d\'un mauvais mot de passe...');
  try {
    await openEnvelope(bytes, 'wrong-password');
    console.error('  ✗ un mauvais mot de passe a été accepté !');
    failures++;
  } catch (e) {
    console.log(`  ✓ mauvais mot de passe rejeté : ${(e as Error).message}`);
  }

  if (failures > 0) {
    console.error(`\n✗ ${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ interop OK — l\'extension lit les coffres MagicPassword (Dart)');
}

main().catch((e) => {
  console.error('✗ erreur inattendue :', e);
  process.exit(1);
});
