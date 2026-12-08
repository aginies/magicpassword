/**
 * Génère un coffre scellé par l'extension (TS → Dart) pour l'interop.
 *
 * Usage : npx tsx tool/gen_sealed_fixture.ts [entree.mpvault] [sortie.mpvault]
 *
 * Simule le chemin d'écriture du `syncPush` (background.ts) : ouvre la
 * fixture Dart avec le mot de passe maître, applique les patches canoniques
 * (`set-credentials` sur Example + `add-login`), puis re-scelle avec le
 * `kdfKey` en cache — sans jamais redemander le mot de passe, comme sous
 * verrou.
 *
 * Dart vérifie le résultat avec `core/test/ts_sealed_interop_test.dart`.
 * Les entrées par défaut :
 *   - entrée  : test/fixture.mpvault (dart run tool/gen_test_vault.dart)
 *   - sortie  : test/fixture_ts_sealed.mpvault
 */

import * as fs from 'node:fs';
import * as path from 'node:path';
import { openEnvelope } from '../src/crypto/vault_open.js';
import { sealVault } from '../src/crypto/vault_seal.js';
import { parseKdbx } from '../src/kdbx/parser.js';
import { patchKdbx } from '../src/kdbx/serializer.js';

const PASSWORD = 'test-master-password';

const ROOT = path.join(import.meta.dirname, '..');

async function main(): Promise<void> {
  const inPath = process.argv[2] ?? path.join(ROOT, 'test', 'fixture.mpvault');
  const outPath =
    process.argv[3] ?? path.join(ROOT, 'test', 'fixture_ts_sealed.mpvault');

  if (!fs.existsSync(inPath)) {
    console.error(`✗ coffre d'entrée introuvable : ${inPath}`);
    console.error(
      '  générer avec : cd core && dart run tool/gen_test_vault.dart ' +
        path.join('..', 'extension', 'test', 'fixture.mpvault'),
    );
    process.exit(1);
  }

  const bytes = new Uint8Array(fs.readFileSync(inPath));
  const { innerKdbx, kdfKey, header } = await openEnvelope(bytes, PASSWORD);

  // Les patches canoniques — les mêmes que le test unitaire du serializer.
  const parsed = await parseKdbx(innerKdbx, kdfKey);
  const example = parsed.entries.find((e) => e.title === 'Example');
  if (!example?.uuid) {
    console.error("✗ l'entrée « Example » (avec uuid) est introuvable");
    process.exit(1);
  }

  const patched = await patchKdbx(innerKdbx, kdfKey, [
    {
      op: 'set-credentials',
      uuid: example.uuid,
      password: 'P@ssw0rd!Patched',
      username: 'alice-patched@example.com',
    },
    {
      op: 'add-login',
      title: 'Nouvelle entrée',
      username: 'neo',
      password: 'wake-up',
      url: 'https://matrix.org',
    },
  ]);

  const sealed = await sealVault({
    params: {
      kdfMemoryKiB: header.kdfMemoryKiB,
      kdfIterations: header.kdfIterations,
      kdfParallelism: header.kdfParallelism,
      kdfVersion: header.kdfVersion,
      outerSalt: header.outerSalt,
      kemPublicKey: header.kemPublicKey,
    },
    kdbxBytes: patched,
  });

  fs.writeFileSync(outPath, sealed);
  console.log(`✓ coffre scellé TS écrit : ${outPath} (${sealed.length} o)`);
  console.log('  patches : Example (mot de passe + utilisateur), Nouvelle entrée (ajout)');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});