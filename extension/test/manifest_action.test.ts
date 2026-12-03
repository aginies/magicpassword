/**
 * Test of the default pinning of the icon in the toolbar.
 *
 * No browser exposes a "pin me" API; pinning therefore happens in two distinct
 * places, and both are checked here:
 *
 * 1. **Firefox** — declarative: `action.default_area: "navbar"` puts the icon
 *    in the toolbar as soon as it is installed (without this key Firefox files
 *    it in the extensions panel, `menupanel` being the default).
 * 2. **Chrome** (Edge/Brave/Opera) — impossible: `chrome.action` has neither a
 *    pinning property nor a pinning method, the icon lands in the "puzzle
 *    piece" menu and only the user can pin it. The best on offer is a welcome
 *    page (`welcome.html`) opened on install that shows the 2 clicks — it must
 *    therefore be bundled, copied into `dist/` and translated.
 *
 * Usage: npx tsx test/manifest_action.test.ts
 */

import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';

interface Manifest {
  manifest_version: number;
  action?: {
    default_popup?: string;
    default_icon?: unknown;
    default_area?: string;
  };
}

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

const read = (path: string): string => readFileSync(path, 'utf8');

function main(): void {
  console.log('manifest_action:');

  const manifest = JSON.parse(read('manifest.json')) as Manifest;

  // ── 1. Firefox: declarative pinning ───────────────────────────────────────
  const action = manifest.action;
  if (!action) {
    fail('`action` key missing → no icon in the toolbar');
  } else {
    if (action.default_area === 'navbar') {
      ok('action.default_area = "navbar" (Firefox: icon in the toolbar)');
    } else {
      fail(
        `action.default_area = ${JSON.stringify(action.default_area)} → Firefox files the icon in the extensions panel (expected "navbar")`,
      );
    }
    if (action.default_popup === 'popup.html') {
      ok('action.default_popup = popup.html');
    } else {
      fail(`action.default_popup = ${JSON.stringify(action.default_popup)} (expected popup.html)`);
    }
    if (action.default_icon) ok('action.default_icon present');
    else fail('action.default_icon missing → blank icon in the toolbar');
  }

  // ── 2. Chrome: first-install welcome page ─────────────────────────────────
  // Chrome silently ignores `default_area` (and `browser_specific_settings`):
  // an explicit path on the user side is therefore needed.
  const welcomePath = 'welcome.html';
  if (existsSync(welcomePath)) {
    const html = read(welcomePath);
    ok('welcome.html present');
    if (/<script\s+src="welcome\.js"><\/script>/.test(html)) {
      ok('welcome.html charge welcome.js');
    } else {
      fail('welcome.html does not load welcome.js → frozen page (no script)');
    }
    for (const id of ['chromePin', 'firefoxPin']) {
      if (new RegExp(`id="${id}"`).test(html)) ok(`welcome.html: #${id} block`);
      else fail(`welcome.html: #${id} block missing`);
    }
  } else {
    fail('welcome.html missing → the Chrome user has no pinning hint');
  }

  // The bundler must produce welcome.js and copy welcome.html into dist/.
  const esbuildConfig = read('esbuild.config.mjs');
  if (/welcome:\s*'src\/welcome\.ts'/.test(esbuildConfig)) {
    ok('esbuild: `welcome` entry bundled');
  } else {
    fail("esbuild.config.mjs: entryPoints without `welcome: 'src/welcome.ts'` → welcome.js missing from dist/");
  }
  if (/cpSync\('welcome\.html'/.test(esbuildConfig)) {
    ok('esbuild: welcome.html copied into dist/');
  } else {
    fail("esbuild.config.mjs: welcome.html not copied into dist/ → page not found at runtime");
  }

  // Opened on install only (not on every update).
  const background = read('src/background.ts');
  if (/onInstalled\.addListener/.test(background) && /reason !== 'install'/.test(background)) {
    ok('background: welcome.html opened on install only');
  } else {
    fail('src/background.ts: no welcome.html opening on `reason === "install"`');
  }

  // ── 3. Translations of the welcome page ──────────────────────────────────
  const langs = readdirSync('_locales').sort();
  const html = existsSync(welcomePath) ? read(welcomePath) : '';
  const keys = new Set(
    [...html.matchAll(/data-i18n(?:-placeholder|-title)?="([^"]+)"/g)].map((m) => m[1]),
  );
  const missingByLang: string[] = [];
  for (const lang of langs) {
    const messages = JSON.parse(
      read(join('_locales', lang, 'messages.json')),
    ) as Record<string, { message: string }>;
    const missing = [...keys].filter((k) => !(k in messages));
    if (missing.length) missingByLang.push(`${lang}: ${missing.join(', ')}`);
  }
  if (missingByLang.length) fail(`welcome.html keys missing → ${missingByLang.join(' | ')}`);
  else ok(`welcome.html: ${keys.size} keys translated into ${langs.join(', ')}`);

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('  → declarative Firefox pinning + Chrome welcome page OK');
}

main();
