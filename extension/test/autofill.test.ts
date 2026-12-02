/**
 * Tests du remplissage : logique de sélection (pure) + garde-fous du manifeste
 * et du câblage content/background.
 *
 * Ce qui est verrouillé ici :
 * 1. le panneau ne mélange plus tout — entrées de la page d'abord, les autres
 *    derrière « Afficher toutes les entrées » ;
 * 2. le remplissage automatique ne remplit QUE sur correspondance d'URL, jamais
 *    par-dessus une saisie en cours, et une seule fois par document ;
 * 3. les formulaires en iframe sont couverts (`all_frames`) sans badge en
 *    double (une seule frame principale), et la correspondance d'URL se fait
 *    toujours avec l'URL de la frame qui remplit — jamais celle de la page
 *    hôte (une iframe tierce ne doit pas capter le mot de passe du site) ;
 * 4. le raccourci clavier « dernière entrée utilisée » existe et refuse de
 *    remplir un site qui ne correspond pas à l'entrée.
 *
 * Usage : npx tsx test/autofill.test.ts
 */

import { readFileSync } from 'node:fs';

import {
  orderMatched,
  partitionEntries,
  pickAutofill,
  shouldAutofill,
  type AutofillContext,
  type LastUsedBySite,
} from '../src/autofill.js';
import type { KdbxEntry } from '../src/kdbx/parser.js';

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

function entry(title: string, url: string): KdbxEntry {
  return {
    title,
    url,
    username: `${title.toLowerCase()}@example.com`,
    password: 'secret',
    notes: '',
    tags: '',
    groupPath: '',
    favorite: false,
    entryType: '',
    otp: '',
  };
}

const bank = entry('Banque', 'https://banque.fr/login');
const bankDeep = entry('Banque pro', 'https://banque.fr/pro');
const mail = entry('Mail', 'https://mail.example.org');
const shop = entry('Boutique', 'shop.example.net');
const noUrl = entry('Sans URL', '');

// ─── 1. Répartition par URL ─────────────────────────────────────────────────

console.log('partitionEntries:');
{
  const { matched, others } = partitionEntries(
    [bank, mail, shop, noUrl],
    'https://banque.fr/login?next=/home',
  );
  eq(matched.map((e) => e.title), ['Banque'], 'même hôte + chemin → matched');
  eq(others.map((e) => e.title), ['Mail', 'Boutique', 'Sans URL'], 'le reste');
  eq(
    matched.length + others.length,
    4,
    'aucune entrée perdue dans la répartition',
  );
}
{
  // Le chemin de l'entrée est un préfixe : une sous-page correspond.
  const { matched } = partitionEntries(
    [bank, bankDeep],
    'https://banque.fr/pro/accounts',
  );
  eq(matched.map((e) => e.title), ['Banque pro'], 'préfixe de chemin');
}
{
  // Hôte différent : rien ne correspond, même avec un domaine proche.
  const { matched } = partitionEntries([bank], 'https://banque.fr.evil.com/');
  eq(matched.length, 0, 'hôte usurpé (suffixe) → aucune correspondance');
}
{
  // Entrée sans URL : jamais dans `matched` (donc jamais auto-remplie).
  const { matched } = partitionEntries([noUrl], 'https://anything.test/');
  eq(matched.length, 0, 'entrée sans URL → jamais correspondante');
}

// ─── 2. Choix pour le remplissage automatique ───────────────────────────────

console.log('pickAutofill:');
{
  const picked = pickAutofill([mail, bank], 'https://banque.fr/login');
  eq(picked?.title, 'Banque', 'choisit l’entrée correspondante (pas la première)');
}
{
  const picked = pickAutofill([mail, shop], 'https://inconnu.test/');
  eq(picked, null, 'aucune correspondance → null (on ne remplit rien)');
}
{
  // Entrée https sur page http : jamais de remplissage en clair sur le réseau.
  const picked = pickAutofill([bank], 'http://banque.fr/login');
  eq(picked, null, 'entrée https sur page http → rien à remplir');
}

// ─── 2b. Dernière entrée utilisée par site ──────────────────────────────────

console.log('pickAutofill + orderMatched (dernière utilisée par site):');
{
  // Site à deux comptes : l'historique pointe sur le second → c'est lui qui
  // est choisi, pas la première du coffre.
  const lastUsed: LastUsedBySite = {
    [bankDeep.url]: { username: bankDeep.username, at: 2000 },
  };
  const picked = pickAutofill(
    [bank, bankDeep],
    'https://banque.fr/pro/accounts',
    lastUsed,
  );
  eq(picked?.title, 'Banque pro', 'l’entrée la plus récente pour ce site est choisie');
}
{
  // Historique présent mais pour une autre entrée du site : repli sur la
  // première correspondante (jamais de choix « au hasard »).
  const lastUsed: LastUsedBySite = {
    [mail.url]: { username: mail.username, at: 2000 },
  };
  const picked = pickAutofill([bank, bankDeep], 'https://banque.fr/pro', lastUsed);
  eq(picked?.title, 'Banque pro', 'historique hors site → repli sur la première');
}
{
  // Historique vide / absent : comportement d'avant (première correspondante).
  const picked = pickAutofill([bank, bankDeep], 'https://banque.fr/pro', {});
  eq(picked?.title, 'Banque pro', 'historique vide → première correspondante');
}
{
  // Ordre du panneau : la plus récente d'abord, les autres dans l'ordre du
  // coffre (tri stable).
  const lastUsed: LastUsedBySite = {
    [bank.url]: { username: bank.username, at: 1000 },
  };
  const ordered = orderMatched([bankDeep, bank], lastUsed);
  eq(
    ordered.map((e) => e.title),
    ['Banque', 'Banque pro'],
    'la dernière utilisée passe en tête',
  );
  const untouched = orderMatched([bankDeep, bank]);
  eq(
    untouched.map((e) => e.title),
    ['Banque pro', 'Banque'],
    'sans historique, l’ordre du coffre est conservé',
  );
}

// ─── 3. Décision de remplir ─────────────────────────────────────────────────

console.log('shouldAutofill:');
{
  const base: AutofillContext = {
    enabled: true,
    primaryFrame: true,
    alreadyFilled: false,
    fieldsEmpty: true,
    entry: bank,
  };
  eq(shouldAutofill(base), true, 'tout est réuni → remplissage');

  const cases: Array<[string, AutofillContext]> = [
    ['option désactivée', { ...base, enabled: false }],
    ['sous-frame', { ...base, primaryFrame: false }],
    ['déjà rempli', { ...base, alreadyFilled: true }],
    ['champs déjà saisis', { ...base, fieldsEmpty: false }],
    ['aucune entrée correspondante', { ...base, entry: null }],
  ];
  for (const [label, ctx] of cases) {
    eq(shouldAutofill(ctx), false, `refuse si ${label}`);
  }
}

// ─── 4. Manifeste : frames + raccourci ──────────────────────────────────────

console.log('manifeste:');
interface Manifest {
  content_scripts?: Array<{ matches?: string[]; all_frames?: boolean }>;
  commands?: Record<
    string,
    { suggested_key?: Record<string, string>; description?: string }
  >;
  permissions?: string[];
}
const manifest = JSON.parse(readFileSync('manifest.json', 'utf8')) as Manifest;

if (manifest.content_scripts?.[0]?.all_frames === true) {
  ok('content_scripts.all_frames = true (formulaires en iframe couverts)');
} else {
  fail('content_scripts.all_frames absent → les logins en iframe n’ont pas de badge');
}
if ((manifest.content_scripts?.[0]?.matches ?? []).includes('https://*/*')) {
  ok('content_scripts.matches couvre https');
} else {
  fail('content_scripts.matches ne couvre pas https://*/*');
}

const cmd = manifest.commands?.['fill-last-used'];
if (!cmd) {
  fail('commands["fill-last-used"] absent → aucun raccourci clavier');
} else {
  ok('commands["fill-last-used"] déclaré');
  const key = cmd.suggested_key?.default ?? '';
  if (/^(Ctrl|Alt)\+(Shift\+)?[A-Z]$/.test(key) || /Ctrl\+Shift\+[A-Z]/.test(key)) {
    ok(`raccourci par défaut = ${key}`);
  } else {
    fail(`suggested_key.default = ${JSON.stringify(key)} (invalide pour Chrome)`);
  }
  const mac = cmd.suggested_key?.mac ?? '';
  if (mac.startsWith('Command+') || mac.startsWith('MacCtrl+')) {
    ok(`raccourci macOS = ${mac}`);
  } else {
    fail(`suggested_key.mac = ${JSON.stringify(mac)} (doit commencer par Command+/MacCtrl+)`);
  }
  if (/^__MSG_[A-Za-z0-9_]+__$/.test(cmd.description ?? '')) {
    ok('description du raccourci localisée (__MSG_…__)');
  } else {
    fail('description du raccourci non localisée');
  }
}

// ─── 5. Câblage content / background / popup ────────────────────────────────

console.log('câblage:');
const content = readFileSync('src/content.ts', 'utf8');
const background = readFileSync('src/background.ts', 'utf8');
const popupTs = readFileSync('src/popup.ts', 'utf8');

const wiring: Array<[boolean, string, string]> = [
  [
    /case 'PING_FORM'/.test(content),
    'content : répond à la sonde PING_FORM',
    'content.ts ne répond pas à PING_FORM → la frame du haut ne peut pas être interrogée',
  ],
  [
    /case 'FILL_ENTRY'/.test(content) && /isPrimaryFrame/.test(content),
    'content : remplit sur FILL_ENTRY (frame principale seulement)',
    'content.ts n’implémente pas FILL_ENTRY / ne vérifie pas isPrimaryFrame',
  ],
  [
    /const PAGE_URL = \(\(\) => \{/.test(content) &&
      /partitionEntries\(resp\.entries, PAGE_URL\)/.test(content),
    'content : correspondance sur l’URL de la frame, pas de la page hôte',
    'content.ts ne compare pas avec sa propre URL → une iframe peut se servir dans les identifiants du site hôte',
  ],
  [
    /matchesUrl\(msg\.entry\.url, PAGE_URL\)/.test(content),
    'content : FILL_ENTRY revalide l’URL de la frame',
    'content.ts remplit sur FILL_ENTRY sans revérifier l’URL de la frame',
  ],
  [
    /commands\.onCommand\.addListener/.test(background) &&
      /fill-last-used/.test(background),
    'background : écoute le raccourci fill-last-used',
    'background.ts sans listener de commande → raccourci inerte',
  ],
  [
    /matchesUrl\(entry\.url, tabUrl\)/.test(background),
    'background : le raccourci vérifie que l’entrée correspond à la page',
    'background.ts remplit sans vérifier l’URL → identifiants sur un site non prévu',
  ],
  [
    /case 'NOTE_USED'/.test(background),
    'background : mémorise la dernière entrée utilisée',
    'background.ts n’enregistre pas NOTE_USED → le raccourci n’a pas de cible',
  ],
  [
    !/pageUrl/.test(background),
    'background : ne fournit pas l’URL de l’onglet (chaque frame compare la sienne)',
    'GET_ENTRIES renvoie l’URL de l’onglet → une iframe peut faire la correspondance sur un autre site',
  ],
  [
    /storage\.local\.set\(\{ \[AUTOFILL_KEY\]/.test(popupTs),
    'popup : la case écrit le réglage dans storage.local',
    'popup.ts n’écrit pas autofillOnLoad',
  ],
  [
    /autofillOnLoad/.test(content),
    'content : lit le réglage autofillOnLoad',
    'content.ts ignore le réglage autofillOnLoad',
  ],
  [
    /includes\('username'\)/.test(content) && /looksLikeLoginForm/.test(content),
    'content : détecte une étape « identifiant seul » (autocomplete=username, ou nom de champ dans un formulaire de connexion)',
    'content.ts ne détecte pas les connexions en deux temps → aucun badge sur ces pages',
  ],
  [
    /fillForm\(entry, true\)/.test(content),
    'content : remplissage automatique sans écrasement (seuls les champs vides)',
    'content.ts remplit automatiquement par-dessus un champ déjà renseigné',
  ],
  // ── Exposition minimale du coffre (revue de sécurité) ──
  [
    /case 'GET_ALL_ENTRIES'/.test(background) && /sender\.url/.test(background),
    'background : GET_ENTRIES filtré par URL de la frame (sender.url), liste complète sur demande explicite',
    'background.ts renvoie tout le coffre déchiffré à n’importe quelle page sans filtrage',
  ],
  [
    /startsWith\(\s*browser\.runtime\.getURL\(''\),?\s*\)/.test(background),
    'background : les pages d’extension (fenêtre dédiée incluse, qui a un sender.tab) reçoivent la liste complète',
    'background.ts distingue par sender.tab → la fenêtre dédiée est filtrée comme une page web (« Coffre vide »)',
  ],
  [
    /case 'FILL_ACCEPT'/.test(background) && /sender\.frameId/.test(background),
    'background : le raccourci n’envoie l’entrée qu’à la frame acceptante (ciblé)',
    'background.ts diffuse le mot de passe à toutes les frames (iframes tierces incluses)',
  ],
  [
    /type: 'FILL_OFFER',\s*nonce,/.test(background),
    'background : l’offre FILL_OFFER ne contient aucun secret',
    'background.ts joint l’entrée (mot de passe) à l’offre diffusée',
  ],
  [
    /case 'FILL_OFFER'/.test(content) && /type: 'FILL_ACCEPT'/.test(content),
    'content : répond à l’offre par FILL_ACCEPT (frame principale seulement)',
    'content.ts n’implémente pas le protocole offre/acceptation',
  ],
  // ── Auto-lock dur + presse-papiers ──
  [
    /alarms\.onAlarm/.test(background) && /'vault-lock'/.test(background),
    'background : verrouillage dur par alarme (purge même sans requête)',
    'background.ts ne purge le coffre qu’à la lecture suivante (auto-lock paresseux)',
  ],
  [
    /case 'CLIPBOARD_COPIED'/.test(background) && /'clipboard-clear'/.test(background),
    'background : effacement différé du presse-papiers après copie d’un secret',
    'background.ts ne programme pas l’effacement du presse-papiers',
  ],
  [
    // Le popup ne persiste en storage.local que le réglage autofill (booléen) :
    // jamais de mot de passe ni de fichier (le « Mémoriser » est supprimé, le
    // jeton de session vit en storage.session, géré par le background).
    !/storage\.local\.set\([^)]*[Pp]assword/.test(popupTs) &&
      !/storage\.local\.set\([^)]*bytesB64/.test(popupTs),
    'popup : storage.local ne contient que le réglage autofill (jamais de secret)',
    'popup.ts stocke un secret (mot de passe, fichier) en storage.local',
  ],
  [
    !/"scripting"/.test(readFileSync('manifest.json', 'utf8')) &&
      /"alarms"/.test(readFileSync('manifest.json', 'utf8')),
    'manifeste : permission scripting (inutilisée) retirée, alarms déclarée',
    'manifest.json : permissions incohérentes avec le code',
  ],
  // ── Revue de sécurité 0.7.2 : sync durcie, messages sensibles gardés ──
  [
    /isAllowedServerUrl/.test(readFileSync('src/sync/sync_client.ts', 'utf8')) &&
      /u\.protocol === 'https:'/.test(readFileSync('src/sync/sync_client.ts', 'utf8')),
    'sync : https obligatoire (http toléré sur localhost uniquement)',
    'sync_client.ts accepte http:// distant → mot de passe serveur et jeton en clair',
  ],
  [
    /checksum/.test(background) && /sha256\(bytes\)/.test(background),
    'background : checksum du blob vérifié avant déchiffrement (sync)',
    'background.ts ne vérifie pas le checksum du contrat serveur',
  ],
  [
    /error: 'forbidden'/.test(background) &&
      /case 'SET_SETTINGS': \{\s*if \(!fromExtensionPage\)/.test(background) &&
      /case 'SYNC_UNLOCK': \{\s*if \(!fromExtensionPage\)/.test(background),
    'background : réglages / sync / ouverture / verrouillage réservés aux pages de l’extension',
    'background.ts accepte les messages sensibles depuis un content script',
  ],
  [
    /SYNC_TOKEN_KEY,\s*LAST_BLOB_KEY,/.test(background) &&
      /resp\?\.error === 'auth'/.test(popupTs),
    'background+popup : verrouillage purge la session ; jeton refusé → re-saisie serveur',
    'LOCK laisse le jeton de session, ou un jeton refusé ne réaffiche pas le champ serveur',
  ],
  // ── « Rester connecté » : jeton persisté, jamais le mot de passe serveur ──
  [
    /storage\.local\.set\(\{ \[PERSISTED_TOKEN_KEY\]: token \}\)/.test(background) &&
      /persisted\[PERSISTED_TOKEN_KEY\]/.test(background),
    'sync : jeton persisté à la connexion, réutilisé sans mot de passe serveur',
    'background.ts ne persiste pas le jeton (re-saisie serveur à chaque redémarrage)',
  ],
  [
    /stored\[SYNC_TOKEN_KEY\] \|\| persisted\[PERSISTED_TOKEN_KEY\]/.test(background),
    'sync : hasToken reflète session OU jeton persisté',
    'GET_SETTINGS ignore le jeton persisté → champ serveur affiché à tort',
  ],
  [
    /const accountChanged[\s\S]{0,450}PERSISTED_TOKEN_KEY/.test(background) &&
      /e instanceof SyncAuthError[\s\S]{0,350}PERSISTED_TOKEN_KEY/.test(background),
    'sync : jetons effacés si serveur/email change ou si le serveur les refuse',
    'un jeton de l’ancien compte pourrait partir vers un autre serveur',
  ],
  [
    /p\.pathname === ep \|\| p\.pathname\.startsWith\(ep \+ '\/'\)/.test(
      readFileSync('src/url_match.ts', 'utf8'),
    ) && /e\.port !== p\.port/.test(readFileSync('src/url_match.ts', 'utf8')),
    'url_match : frontière de segment + port (pas de préfixe naïf)',
    'url_match.ts matche /app sur /application ou ignore le port',
  ],
  [
    /case 'OPEN_UNLOCK_WINDOW'/.test(background) &&
      /windows\.create/.test(background) &&
      /type: 'OPEN_UNLOCK_WINDOW'/.test(content),
    'badge verrouillé : le clic ouvre la fenêtre de déverrouillage (jamais de clic mort)',
    'content/background : clic sur le badge sans réponse quand le coffre est verrouillé',
  ],
];

for (const [condition, success, failure] of wiring) {
  if (condition) ok(success);
  else fail(failure);
}

if (failures > 0) {
  console.error(`\n${failures} échec(s)`);
  process.exit(1);
}
console.log('\n✓ remplissage : logique et câblage OK');
