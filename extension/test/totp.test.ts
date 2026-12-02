/**
 * Tests TOTP (`src/totp.ts`) : calcul des codes et lecture des champs du coffre.
 *
 * Ce qui est verrouillé ici :
 * 1. les codes sont **exacts** — vecteurs de la RFC 6238 (SHA1, SHA256, SHA512) :
 *    un code faux fait échouer la connexion et donne l'impression que le
 *    gestionnaire est cassé ;
 * 2. les trois conventions de stockage du coffre sont lues (URI `otpauth://`
 *    complète, secret Base32 nu, entrée KeePassXC historique recomposée par le
 *    parser en URI) ;
 * 3. tout ce qui n'est pas un secret exploitable renvoie `null` — mieux vaut
 *    laisser le champ vide que saisir n'importe quoi ;
 * 4. HOTP (codes à compteur) est refusé : il ne peut pas être rejoué.
 *
 * Usage : npx tsx test/totp.test.ts
 */

import {
  base32Decode,
  otpFromEntry,
  parseOtp,
  totpCodeAt,
  totpSecondsLeft,
  type OtpAlgorithm,
} from '../src/totp.js';

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

function eq<T>(actual: T, expected: T, label: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) ok(`${label} = ${e}`);
  else fail(`${label} : attendu ${e}, obtenu ${a}`);
}

/** Base32 des secrets de la RFC 6238 (annexe B). */
const SEEDS: Record<OtpAlgorithm, string> = {
  SHA1: 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
  SHA256: 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA',
  SHA512:
    'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA',
};

/** Vecteurs publiés (8 chiffres), mêmes instants pour les trois algorithmes. */
const VECTORS: Array<[number, Record<OtpAlgorithm, string>]> = [
  [59, { SHA1: '94287082', SHA256: '46119246', SHA512: '90693936' }],
  [1111111109, { SHA1: '07081804', SHA256: '68084774', SHA512: '25091201' }],
  [1111111111, { SHA1: '14050471', SHA256: '67062674', SHA512: '99943326' }],
  [1234567890, { SHA1: '89005924', SHA256: '91819424', SHA512: '93441116' }],
  [2000000000, { SHA1: '69279037', SHA256: '90698825', SHA512: '38618901' }],
  [20000000000, { SHA1: '65353130', SHA256: '77737706', SHA512: '47863826' }],
];

console.log('vecteurs RFC 6238 :');
for (const algorithm of ['SHA1', 'SHA256', 'SHA512'] as OtpAlgorithm[]) {
  for (const [time, expected] of VECTORS) {
    const config = parseOtp(
      `otpauth://totp/Test?secret=${SEEDS[algorithm]}&algorithm=${algorithm}&digits=8&period=30`,
    );
    if (!config) {
      fail(`${algorithm} : URI non analysée`);
      continue;
    }
    eq(totpCodeAt(config, time), expected[algorithm], `${algorithm} T=${time}`);
  }
}

console.log('lecture d’une URI otpauth:// :');
{
  const config = parseOtp(
    'otpauth://totp/Banque%3Amoi%40exemple.fr?secret=JBSWY3DPEHPK3PXP&issuer=Banque&digits=6&period=60&algorithm=SHA256',
  );
  eq(config?.label, 'Banque:moi@exemple.fr', 'libellé décodé');
  eq(config?.period, 60, 'période');
  eq(config?.digits, 6, 'chiffres');
  eq(config?.algorithm, 'SHA256', 'algorithme');
  eq(config?.secret.length, 10, 'secret décodé (octets)');

  // Paramètres absents : défauts de l'écosystème.
  const defaults = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP');
  eq(defaults?.digits, 6, 'chiffres par défaut');
  eq(defaults?.period, 30, 'période par défaut');
  eq(defaults?.algorithm, 'SHA1', 'algorithme par défaut');

  // Paramètres fantaisistes : on retombe sur les défauts plutôt que de produire
  // un code qui n'aura aucune chance d'être accepté.
  const wild = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP&digits=99&period=0');
  eq(wild?.digits, 6, 'chiffres hors bornes → défaut');
  eq(wild?.period, 30, 'période hors bornes → défaut');
}

console.log('secret Base32 nu (KeePassXC historique) :');
{
  const config = parseOtp('JBSW Y3DP EHPK 3PXP');
  eq(config?.digits, 6, 'chiffres');
  eq(config?.period, 30, 'période');
  eq(config?.secret.length, 10, 'espaces ignorés');

  // Le parser recompose les champs `TOTP Seed` + `TOTP Settings` en URI.
  const legacy = parseOtp(
    'otpauth://totp/?secret=JBSWY3DPEHPK3PXP&period=60&digits=8&algorithm=SHA256',
  );
  eq(legacy?.period, 60, 'réglages repris (période)');
  eq(legacy?.digits, 8, 'réglages repris (chiffres)');
}

console.log('entrées du coffre :');
{
  const withUri = {
    otp: 'otpauth://totp/Banque?secret=JBSWY3DPEHPK3PXP',
  };
  eq(otpFromEntry(withUri)?.digits, 6, 'entrée avec URI');
  eq(otpFromEntry({ otp: '' }), null, 'entrée sans 2FA');
  eq(otpFromEntry({ otp: '   ' }), null, 'champ vide');
  eq(otpFromEntry(null), null, 'entrée absente');
}

console.log('entrées refusées (jamais de code au hasard) :');
{
  eq(parseOtp(''), null, 'chaîne vide');
  eq(parseOtp('ceci n’est pas un secret'), null, 'texte libre');
  eq(parseOtp('otpauth://totp/X'), null, 'URI sans secret');
  eq(parseOtp('otpauth://totp/X?secret=!!!!'), null, 'secret Base32 invalide');
  eq(parseOtp('otpauth://hotp/X?secret=JBSWY3DPEHPK3PXP&counter=1'), null, 'HOTP refusé');
  eq(parseOtp('https://exemple.fr/otpauth'), null, 'autre protocole');
  eq(base32Decode(''), null, 'base32 vide');
  eq(base32Decode('0189'), null, 'base32 hors alphabet');
}

console.log('compte à rebours :');
{
  const config = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP&period=30');
  if (!config) fail('config absente');
  else {
    eq(totpSecondsLeft(config, 0), 30, 'début de période');
    eq(totpSecondsLeft(config, 29), 1, 'fin de période');
    eq(totpSecondsLeft(config, 30), 30, 'période suivante');
    // Deux instants d'une même fenêtre donnent le même code ; le suivant non.
    eq(totpCodeAt(config, 1) === totpCodeAt(config, 29), true, 'code stable sur la fenêtre');
    eq(totpCodeAt(config, 1) === totpCodeAt(config, 31), false, 'code renouvelé');
    // Le code d'une entrée à 8 chiffres fait bien 8 caractères zéro-comblés.
    const eight = parseOtp(
      'otpauth://totp/X?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8',
    );
    if (eight) eq(totpCodeAt(eight, 59), '94287082', '8 chiffres');
  }
}

if (failures > 0) {
  console.error(`\n✗ ${failures} test(s) TOTP en échec`);
  process.exit(1);
}
console.log('\n✓ TOTP OK');
