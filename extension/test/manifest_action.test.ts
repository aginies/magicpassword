/**
 * Test de l'épinglage par défaut de l'icône dans la barre d'outils.
 *
 * Aucun navigateur n'expose d'API « épingle-moi » ; l'épinglage se joue donc
 * en deux endroits distincts, et les deux sont vérifiés ici :
 *
 * 1. **Firefox** — c'est déclaratif : `action.default_area: "navbar"` place
 *    l'icône dans la barre d'outils dès l'installation (sans cette clé Firefox
 *    la range dans le panneau des extensions, `menupanel` étant le défaut).
 * 2. **Chrome** (Edge/Brave/Opera) — impossible : `chrome.action` n'a ni
 *    propriété ni méthode d'épinglage, l'icône atterrit dans le menu « pièce de
 *    puzzle » et seul l'utilisateur peut l'épingler. Le mieux offert est une
 *    page d'accueil (`welcome.html`) ouverte à l'installation qui montre les
 *    2 clics — elle doit donc être bundlée, copiée dans `dist/` et traduite.
 *
 * Usage : npx tsx test/manifest_action.test.ts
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

  // ── 1. Firefox : épinglage déclaratif ─────────────────────────────────────
  const action = manifest.action;
  if (!action) {
    fail('clé `action` absente → aucune icône dans la barre d’outils');
  } else {
    if (action.default_area === 'navbar') {
      ok('action.default_area = "navbar" (Firefox : icône dans la barre d’outils)');
    } else {
      fail(
        `action.default_area = ${JSON.stringify(action.default_area)} → Firefox range l’icône dans le panneau des extensions (attendu "navbar")`,
      );
    }
    if (action.default_popup === 'popup.html') {
      ok('action.default_popup = popup.html');
    } else {
      fail(`action.default_popup = ${JSON.stringify(action.default_popup)} (attendu popup.html)`);
    }
    if (action.default_icon) ok('action.default_icon présent');
    else fail('action.default_icon absent → icône vide dans la barre d’outils');
  }

  // ── 2. Chrome : page d'accueil de première installation ───────────────────
  // Chrome ignore `default_area` (et `browser_specific_settings`) sans erreur :
  // il faut donc un chemin explicite côté utilisateur.
  const welcomePath = 'welcome.html';
  if (existsSync(welcomePath)) {
    const html = read(welcomePath);
    ok('welcome.html présent');
    if (/<script\s+src="welcome\.js"><\/script>/.test(html)) {
      ok('welcome.html charge welcome.js');
    } else {
      fail('welcome.html ne charge pas welcome.js → page figée (aucun script)');
    }
    for (const id of ['chromePin', 'firefoxPin']) {
      if (new RegExp(`id="${id}"`).test(html)) ok(`welcome.html : bloc #${id}`);
      else fail(`welcome.html : bloc #${id} manquant`);
    }
  } else {
    fail('welcome.html absent → l’utilisateur Chrome n’a aucune indication d’épinglage');
  }

  // Le bundler doit produire welcome.js et copier welcome.html dans dist/.
  const esbuildConfig = read('esbuild.config.mjs');
  if (/welcome:\s*'src\/welcome\.ts'/.test(esbuildConfig)) {
    ok('esbuild : entrée `welcome` bundlée');
  } else {
    fail("esbuild.config.mjs : entryPoints sans `welcome: 'src/welcome.ts'` → welcome.js absent de dist/");
  }
  if (/cpSync\('welcome\.html'/.test(esbuildConfig)) {
    ok('esbuild : welcome.html copié dans dist/');
  } else {
    fail("esbuild.config.mjs : welcome.html non copié dans dist/ → page introuvable au runtime");
  }

  // Ouverture à l'installation uniquement (pas à chaque mise à jour).
  const background = read('src/background.ts');
  if (/onInstalled\.addListener/.test(background) && /reason !== 'install'/.test(background)) {
    ok('background : welcome.html ouvert à l’installation seulement');
  } else {
    fail('src/background.ts : pas d’ouverture de welcome.html sur `reason === "install"`');
  }

  // ── 3. Traductions de la page d'accueil ──────────────────────────────────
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
    if (missing.length) missingByLang.push(`${lang} : ${missing.join(', ')}`);
  }
  if (missingByLang.length) fail(`clés de welcome.html absentes → ${missingByLang.join(' | ')}`);
  else ok(`welcome.html : ${keys.size} clés traduites dans ${langs.join(', ')}`);

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('  → épinglage Firefox déclaratif + accueil Chrome OK');
}

main();
