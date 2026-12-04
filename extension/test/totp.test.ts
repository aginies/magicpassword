/**
 * TOTP tests (`src/totp.ts`): code computation and vault field reading.
 *
 * What is locked here:
 * 1. the codes are **exact** — RFC 6238 vectors (SHA1, SHA256, SHA512): a wrong
 *    code makes the sign-in fail and gives the impression that the manager is
 *    broken;
 * 2. the three vault storage conventions are read (full `otpauth://` URI, bare
 *    Base32 secret, legacy KeePassXC entry recomposed into a URI by the parser);
 * 3. anything that is not a usable secret returns `null` — better an empty
 *    field than anything typed in;
 * 4. HOTP (counter codes) is refused: it cannot be replayed.
 *
 * Usage: npx tsx test/totp.test.ts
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
  else fail(`${label}: expected ${e}, got ${a}`);
}

/** Base32 of the RFC 6238 secrets (annex B). */
const SEEDS: Record<OtpAlgorithm, string> = {
  SHA1: 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
  SHA256: 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA',
  SHA512:
    'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA',
};

/** Published vectors (8 digits), same instants for the three algorithms. */
const VECTORS: Array<[number, Record<OtpAlgorithm, string>]> = [
  [59, { SHA1: '94287082', SHA256: '46119246', SHA512: '90693936' }],
  [1111111109, { SHA1: '07081804', SHA256: '68084774', SHA512: '25091201' }],
  [1111111111, { SHA1: '14050471', SHA256: '67062674', SHA512: '99943326' }],
  [1234567890, { SHA1: '89005924', SHA256: '91819424', SHA512: '93441116' }],
  [2000000000, { SHA1: '69279037', SHA256: '90698825', SHA512: '38618901' }],
  [20000000000, { SHA1: '65353130', SHA256: '77737706', SHA512: '47863826' }],
];

console.log('RFC 6238 vectors:');
for (const algorithm of ['SHA1', 'SHA256', 'SHA512'] as OtpAlgorithm[]) {
  for (const [time, expected] of VECTORS) {
    const config = parseOtp(
      `otpauth://totp/Test?secret=${SEEDS[algorithm]}&algorithm=${algorithm}&digits=8&period=30`,
    );
    if (!config) {
      fail(`${algorithm}: URI not parsed`);
      continue;
    }
    eq(totpCodeAt(config, time), expected[algorithm], `${algorithm} T=${time}`);
  }
}

console.log('reading an otpauth:// URI:');
{
  const config = parseOtp(
    'otpauth://totp/Bank%3Ame%40example.fr?secret=JBSWY3DPEHPK3PXP&issuer=Bank&digits=6&period=60&algorithm=SHA256',
  );
  eq(config?.label, 'Bank:me@example.fr', 'decoded label');
  eq(config?.period, 60, 'period');
  eq(config?.digits, 6, 'digits');
  eq(config?.algorithm, 'SHA256', 'algorithm');
  eq(config?.secret.length, 10, 'decoded secret (bytes)');

  // Missing parameters: ecosystem defaults.
  const defaults = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP');
  eq(defaults?.digits, 6, 'default digits');
  eq(defaults?.period, 30, 'default period');
  eq(defaults?.algorithm, 'SHA1', 'default algorithm');

  // Wild parameters: fall back to the defaults rather than produce a code that
  // has no chance of being accepted.
  const wild = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP&digits=99&period=0');
  eq(wild?.digits, 6, 'out-of-range digits → default');
  eq(wild?.period, 30, 'out-of-range period → default');
}

console.log('bare Base32 secret (legacy KeePassXC):');
{
  const config = parseOtp('JBSW Y3DP EHPK 3PXP');
  eq(config?.digits, 6, 'digits');
  eq(config?.period, 30, 'period');
  eq(config?.secret.length, 10, 'spaces ignored');

  // The parser recomposes the `TOTP Seed` + `TOTP Settings` fields into a URI.
  const legacy = parseOtp(
    'otpauth://totp/?secret=JBSWY3DPEHPK3PXP&period=60&digits=8&algorithm=SHA256',
  );
  eq(legacy?.period, 60, 'settings carried over (period)');
  eq(legacy?.digits, 8, 'settings carried over (digits)');
}

console.log('vault entries:');
{
  const withUri = {
    otp: 'otpauth://totp/Bank?secret=JBSWY3DPEHPK3PXP',
  };
  eq(otpFromEntry(withUri)?.digits, 6, 'entry with a URI');
  eq(otpFromEntry({ otp: '' }), null, 'entry without 2FA');
  eq(otpFromEntry({ otp: '   ' }), null, 'empty field');
  eq(otpFromEntry(null), null, 'entry missing');
}

console.log('refused inputs (never a random code):');
{
  eq(parseOtp(''), null, 'empty string');
  eq(parseOtp('this is not a secret.'), null, 'free text');
  eq(parseOtp('otpauth://totp/X'), null, 'URI without a secret');
  eq(parseOtp('otpauth://totp/X?secret=!!!!'), null, 'invalid Base32 secret');
  eq(parseOtp('otpauth://hotp/X?secret=JBSWY3DPEHPK3PXP&counter=1'), null, 'HOTP refused');
  eq(parseOtp('https://example.fr/otpauth'), null, 'other protocol');
  eq(base32Decode(''), null, 'empty base32');
  eq(base32Decode('0189'), null, 'base32 outside the alphabet');
}

console.log('countdown:');
{
  const config = parseOtp('otpauth://totp/X?secret=JBSWY3DPEHPK3PXP&period=30');
  if (!config) fail('missing config');
  else {
    eq(totpSecondsLeft(config, 0), 30, 'start of period');
    eq(totpSecondsLeft(config, 29), 1, 'end of period');
    eq(totpSecondsLeft(config, 30), 30, 'next period');
    // Two instants of the same window give the same code; the next one does not.
    eq(totpCodeAt(config, 1) === totpCodeAt(config, 29), true, 'code stable over the window');
    eq(totpCodeAt(config, 1) === totpCodeAt(config, 31), false, 'code renewed');
    // The code of an 8-digit entry is indeed 8 zero-padded characters.
    const eight = parseOtp(
      'otpauth://totp/X?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8',
    );
    if (eight) eq(totpCodeAt(eight, 59), '94287082', '8 digits');
  }
}

if (failures > 0) {
  console.error(`\n✗ ${failures} failing TOTP test(s)`);
  process.exit(1);
}
console.log('\n✓ TOTP OK');
