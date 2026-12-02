/**
 * Content script : détection des formulaires de connexion + remplissage.
 *
 * - Cherche un champ `input[type=password]` (+ un champ utilisateur proche),
 *   ou, à défaut, un champ « identifiant seul » (étape 1 d'une connexion en
 *   deux temps : le mot de passe n'est pas encore dans le DOM).
 * - Affiche un badge flottant (Shadow DOM, isolé du CSS de la page).
 * - Sur clic : liste d'abord les entrées du coffre dont l'URL correspond à la
 *   page, les autres derrière « Afficher toutes les entrées », puis remplit le
 *   formulaire au choix de l'utilisateur.
 * - Option `autofillOnLoad` (désactivée par défaut) : remplit directement
 *   l'entrée correspondant à l'URL dès que le formulaire apparaît. Sans
 *   correspondance d'URL, rien n'est rempli.
 *
 * Le script tourne dans toutes les frames (`all_frames`) pour couvrir les
 * formulaires de connexion en iframe. Une seule frame est « principale » et
 * affiche le badge : celle du haut si elle a un formulaire, sinon la première
 * sous-frame qui en a un (les autres se taisent → jamais deux badges). La
 * correspondance d'URL se fait toujours avec l'URL de **la frame qui remplit**,
 * jamais celle de la page qui l'héberge : une iframe tierce ne peut donc pas
 * recevoir le mot de passe du site qui l'a embarquée.
 *
 * Aucune donnée n'est stockée ici : les entrées viennent du background.
 *
 * Les libellés suivent la langue du navigateur (`_locales/<langue>/messages.json`).
 */

import {
  sendRequest,
  type ContentFormResponse,
  type ContentMsg,
  type GetEntriesResponse,
  type TopFrameHasFormResponse,
} from './messages.js';
import type { KdbxEntry } from './kdbx/parser.js';
import {
  partitionEntries,
  pickAutofill,
  shouldAutofill,
  type EntryPartition,
} from './autofill.js';
import { t } from './i18n.js';
import { filterEntries } from './search.js';
import browser from './browser.js';
import { matchesUrl } from './url_match.js';

/** Réglage utilisateur : remplissage automatique (désactivé par défaut). */
const AUTOFILL_KEY = 'autofillOnLoad';
/** Délai avant de retenter quand le coffre est verrouillé. */
const LOCKED_RETRY_MS = 5000;

/** Vrai dans la frame du haut (les sous-frames sont des iframes). */
const IS_TOP_FRAME = (() => {
  try {
    return window.top === window.self;
  } catch {
    return false; // accès refusé (frame sandboxée) → on se considère en sous-frame
  }
})();

/**
 * URL de référence pour la correspondance : celle de **cette** frame.
 *
 * Dans la frame du haut c'est l'URL de l'onglet. Dans une iframe c'est l'URL de
 * l'iframe, et pas celle de la page hôte : sinon une iframe tierce (pub,
 * commentaire, widget) posée sur le site de la banque se verrait remplir le mot
 * de passe de la banque, et le tiers le lirait côté serveur.
 */
const PAGE_URL = (() => {
  try {
    return location.href;
  } catch {
    return '';
  }
})();

/** Frame autorisée à afficher le badge et à remplir (cf. `init`). */
let isPrimaryFrame = IS_TOP_FRAME;

let autofillEnabled = false;
/** URL déjà traitée par le remplissage automatique (une tentative par URL). */
let autofillTriedFor: string | null = null;
/**
 * URL dont l'identifiant a déjà été rempli lors d'une étape « identifiant
 * seul ». Distinct de [autofillTriedFor] : cette étape n'est pas terminale, le
 * mot de passe apparaîtra plus loin dans le même document.
 */
let usernameFilledFor: string | null = null;
let autofillInFlight = false;
let autofillRetryAfter = 0;

// ─── Détection du formulaire ─────────────────────────────────────────────────

interface LoginForm {
  user: HTMLInputElement | null;
  /** `null` = étape « identifiant seul » : le mot de passe n'est pas encore là. */
  pass: HTMLInputElement | null;
}

/** Trouve le champ utilisateur le plus proche d'un champ mot de passe. */
function findUsernameField(pass: HTMLInputElement): HTMLInputElement | null {
  const candidates = Array.from(
    document.querySelectorAll<HTMLInputElement>('input:not([type=password])'),
  ).filter((el) => {
    const t = (el.type || 'text').toLowerCase();
    return ['text', 'email', 'tel', ''].includes(t);
  });

  // 1) Même <form> que le mot de passe, avec un nom/id évocateur.
  const form = pass.closest('form');
  const sameForm = form ? candidates.filter((c) => c.closest('form') === form) : [];
  const byName = (list: HTMLInputElement[]) =>
    list.find((c) =>
      /user|login|ident|email|mail|name|account|nom|identifiant/i.test(
        `${c.name} ${c.id} ${c.getAttribute('autocomplete') ?? ''}`,
      ),
    );

  const named = byName(sameForm) ?? byName(candidates);
  if (named) return named;

  // 2) Sinon, le champ texte le plus proche AVANT le mot de passe
  //    (on garde le dernier qui précède `pass` dans l'ordre du document).
  const prev = sameForm.length ? sameForm : candidates;
  let closest: HTMLInputElement | null = null;
  for (const c of prev) {
    if (c.compareDocumentPosition(pass) & Node.DOCUMENT_POSITION_FOLLOWING) {
      closest = c;
    }
  }
  return closest ?? prev[0] ?? null;
}

/** Types de champ pouvant porter un identifiant de connexion. */
const IDENTIFIER_TYPES = ['text', 'email', 'tel', ''];

/**
 * Noms de champ qui désignent un identifiant de connexion.
 *
 * Volontairement étroit : `email`/`user`/`name` sont écartés car ce sont les
 * noms des champs de newsletter et de formulaire de contact — le badge
 * apparaîtrait sur des pages sans rapport.
 */
const IDENTIFIER_NAME = /\b(login|identifiant|ident|username|account|compte|pseudo|nickname)\b/i;

/** Texte d'un bouton de validation d'étape de connexion. */
const LOGIN_SUBMIT_TEXT =
  /suivant|continuer|connexion|connecter|valider|s.inscrire|s.identifier|next|continue|sign.?in|log.?in|submit/i;

/** Le champ est visible (pas un formulaire caché dans un menu déroulant). */
function isVisible(el: HTMLInputElement): boolean {
  // `getClientRects` absent hors navigateur (tests linkedom) : on ne filtre pas.
  if (typeof el.getClientRects !== 'function') return true;
  return el.getClientRects().length > 0;
}

/** Le formulaire ressemble à une étape de connexion (et non à une recherche). */
function looksLikeLoginForm(form: Element): boolean {
  // Un mot de passe dans ce formulaire : c'est la détection « classique » qui
  // s'applique, pas celle-ci.
  if (form.querySelector('input[type="password"]')) return false;
  const submit = form.querySelector('button[type="submit"], input[type="submit"]');
  if (submit) return true;
  return Array.from(form.querySelectorAll('button')).some((b) =>
    LOGIN_SUBMIT_TEXT.test(b.textContent ?? ''),
  );
}

/**
 * Champ « identifiant seul » : première étape d'une connexion en deux temps
 * (identifiant puis mot de passe — Google, Microsoft, Dealabs, HelloCSE…).
 * Aucun `input[type=password]` n'existe encore à ce moment, donc le badge
 * resterait invisible et le remplissage automatique sans cible.
 *
 * Deux signaux, du plus sûr au plus large :
 * 1. `autocomplete` contient `username` — les sites ne le posent que sur un
 *    identifiant de connexion (dealabs, Google…) ;
 * 2. à défaut, un champ nommé comme un identifiant (`login`, `identifiant`…)
 *    dans un petit formulaire qui a un bouton de validation et **pas** de mot
 *    de passe (hellocse : `<input name="login">` + « Suivant »).
 *
 * Une newsletter (`type=email`, `autocomplete=email`) ou une recherche
 * (`name=q`) ne déclenchent donc rien : ni badge, ni remplissage.
 */
function findIdentifierField(): HTMLInputElement | null {
  const candidates = Array.from(
    document.querySelectorAll<HTMLInputElement>('input'),
  ).filter((el) => {
    if (['password', 'hidden'].includes((el.type || '').toLowerCase())) return false;
    if (!IDENTIFIER_TYPES.includes((el.type || 'text').toLowerCase())) return false;
    if (el.readOnly || el.disabled) return false;
    return isVisible(el);
  });

  const explicit = candidates.find((el) =>
    (el.getAttribute('autocomplete') ?? '').toLowerCase().split(/\s+/).includes('username'),
  );
  if (explicit) return explicit;

  return (
    candidates.find((el) => {
      if (!IDENTIFIER_NAME.test(`${el.name} ${el.id}`)) return false;
      const form = el.closest('form');
      return !!form && looksLikeLoginForm(form);
    }) ?? null
  );
}

function findLoginForm(): LoginForm | null {
  const pass = document.querySelector<HTMLInputElement>('input[type="password"]');
  if (pass) return { user: findUsernameField(pass), pass };
  // Étape « identifiant seul » : on ne remplit que le champ utilisateur.
  const user = findIdentifierField();
  return user ? { user, pass: null } : null;
}

/** Champs que le remplissage automatique peut écrire sans rien écraser. */
interface FillTargets {
  user: boolean;
  pass: boolean;
}

const NO_TARGET: FillTargets = { user: false, pass: false };

/**
 * Que peut-on écrire sans écraser une saisie ?
 *
 * - champ mot de passe présent : c'est lui la cible, et il n'est jamais
 *   écrasé ; l'identifiant n'est complété que s'il est vide **ou** s'il porte
 *   déjà l'identifiant de cette entrée (notre propre remplissage de l'étape 1,
 *   ou la même valeur tapée par l'utilisateur) ;
 * - pas de mot de passe (étape « identifiant seul ») : uniquement si le champ
 *   est vide.
 */
function fillTargets(form: LoginForm, entry: KdbxEntry | null): FillTargets {
  if (!entry) return NO_TARGET;
  if (form.pass) {
    if (form.pass.value) return NO_TARGET; // jamais par-dessus une saisie
    if (!form.user) return { user: false, pass: true };
    if (!form.user.value) return { user: true, pass: true };
    // Le champ identifiant est déjà rempli : seulement s'il correspond à l'entrée.
    return form.user.value === entry.username ? { user: false, pass: true } : NO_TARGET;
  }
  return { user: !!form.user && !form.user.value, pass: false };
}

// ─── UI (Shadow DOM) ─────────────────────────────────────────────────────────

const host = document.createElement('mp-autofill-host');
host.style.cssText =
  'all: initial; position: fixed; z-index: 2147483647; bottom: 24px; right: 24px;';
const shadow = host.attachShadow({ mode: 'closed' });

const style = document.createElement('style');
style.textContent = `
  :host { all: initial; }
  * { box-sizing: border-box; font-family: system-ui, -apple-system, sans-serif; }
  .badge {
    display: flex; align-items: center; gap: 8px;
    background: #1e293b; color: #fff; border: none; cursor: pointer;
    padding: 10px 16px; border-radius: 999px; font-size: 14px; font-weight: 600;
    box-shadow: 0 4px 16px rgba(0,0,0,.25);
  }
  .badge:hover { background: #334155; }
  .panel {
    width: 300px; background: #fff; color: #0f172a; border-radius: 12px;
    box-shadow: 0 8px 30px rgba(0,0,0,.3); overflow: hidden;
  }
  .panel header {
    display: flex; align-items: center; justify-content: space-between;
    background: #1e293b; color: #fff; padding: 10px 14px; font-size: 13px; font-weight: 600;
  }
  .panel header button { background: none; border: none; color: #cbd5e1; cursor: pointer; font-size: 16px; }
  .search {
    display: block; width: 100%; border: none; border-bottom: 1px solid #e2e8f0;
    padding: 10px 14px; font-size: 13px; color: #0f172a; background: #fff;
    outline: none; appearance: none;
  }
  .search::placeholder { color: #94a3b8; }
  .search:focus { background: #f8fafc; }
  .list { max-height: 280px; overflow-y: auto; }
  .item {
    display: flex; align-items: center; justify-content: space-between; gap: 8px;
    padding: 10px 14px; cursor: pointer; border-bottom: 1px solid #f1f5f9;
  }
  .item:hover { background: #f8fafc; }
  .item.sel { background: #eff6ff; }
  .item .title { font-size: 14px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .item .user { font-size: 12px; color: #64748b; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .empty { padding: 16px 14px; font-size: 13px; color: #64748b; text-align: center; }
  .more {
    display: block; width: 100%; border: none; background: #f8fafc; color: #0369a1;
    padding: 10px 14px; font-size: 12px; font-weight: 600; cursor: pointer;
    border-top: 1px solid #f1f5f9; text-align: left;
  }
  .more:hover { background: #f1f5f9; }
`;
shadow.appendChild(style);

const badge = document.createElement('button');
badge.className = 'badge';
const badgeIcon = document.createElement('span');
badgeIcon.textContent = '🔑';
const badgeLabel = document.createElement('span');
badgeLabel.textContent = 'MagicPassword';
badge.append(badgeIcon, badgeLabel);
shadow.appendChild(badge);

const panel = document.createElement('div');
panel.className = 'panel';
panel.style.display = 'none';
shadow.appendChild(panel);

let currentForm: LoginForm | null = null;
let flashTimer: number | undefined;

/**
 * État du panneau : entrées du site, autres entrées, requête de recherche et
 * dépliage de « Afficher toutes les entrées ».
 */
interface PanelState {
  matched: KdbxEntry[];
  others: KdbxEntry[];
  query: string;
  showAll: boolean;
  /** Conteneur des entrées (redessiné à chaque frappe). */
  list: HTMLElement;
}

let panelState: PanelState | null = null;
/** Entrée surlignée au clavier (flèches) ; -1 = aucune. */
let selectedIndex = -1;

/** Retour visuel après remplissage automatique (2,5 s). */
function flashFilled(): void {
  if (flashTimer !== undefined) clearTimeout(flashTimer);
  badgeLabel.textContent = `✓ ${t('badgeFilled', 'Rempli')}`;
  flashTimer = window.setTimeout(() => {
    flashTimer = undefined;
    badgeLabel.textContent = 'MagicPassword';
  }, 2500);
}

function makeItem(entry: KdbxEntry): HTMLElement {
  const item = document.createElement('div');
  item.className = 'item';
  const info = document.createElement('div');
  info.style.minWidth = '0';
  const title = document.createElement('div');
  title.className = 'title';
  title.textContent = entry.title || t('untitledEntry', '(sans titre)');
  const user = document.createElement('div');
  user.className = 'user';
  user.textContent = entry.username || entry.url || '';
  info.append(title, user);
  item.appendChild(info);
  item.addEventListener('click', () => fillForm(entry));
  return item;
}

/**
 * Rendu du panneau : champ de recherche en haut, puis la liste.
 *
 * Ordre par défaut : entrées correspondant à la page d'abord, le reste derrière
 * un bouton « Afficher toutes les entrées » — sur un site inconnu la liste
 * n'expose donc pas les identifiants d'un simple coup d'œil. Dès qu'une
 * recherche est tapée, le filtre porte sur **toutes** les entrées (y compris
 * celles encore repliées) : c'est ce qui rend la recherche utile.
 */
function renderPanel({ matched, others }: EntryPartition): void {
  selectedIndex = -1;
  panel.innerHTML = '';

  const list = document.createElement('div');
  list.className = 'list';
  panelState = { matched, others, query: '', showAll: false, list };

  const header = document.createElement('header');
  const headerTitle = document.createElement('span');
  headerTitle.textContent = t('chooseEntry', 'Choisir une entrée');
  header.appendChild(headerTitle);
  const close = document.createElement('button');
  close.textContent = '✕';
  close.setAttribute('aria-label', t('close', 'Fermer'));
  close.addEventListener('click', hidePanel);
  header.appendChild(close);
  panel.appendChild(header);

  const search = document.createElement('input');
  search.className = 'search';
  search.type = 'search';
  search.setAttribute('autocomplete', 'off');
  search.setAttribute('spellcheck', 'false');
  const searchLabel = t('searchEntries', 'Rechercher une entrée…');
  search.setAttribute('placeholder', searchLabel);
  search.setAttribute('aria-label', searchLabel);
  search.addEventListener('input', () => {
    if (!panelState) return;
    panelState.query = search.value;
    selectedIndex = -1;
    renderList();
  });
  search.addEventListener('keydown', (ev: KeyboardEvent) => {
    // La page ne doit pas voir les frappes : beaucoup de sites écoutent les
    // touches au niveau du document (« / », Échap, raccourcis de recherche).
    ev.stopPropagation();
    const shown = shownEntries();
    if (ev.key === 'Escape') {
      ev.preventDefault();
      hidePanel();
      return;
    }
    if (ev.key === 'Enter') {
      ev.preventDefault();
      const entry = shown[selectedIndex >= 0 ? selectedIndex : 0];
      if (entry) fillForm(entry);
      return;
    }
    if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') {
      if (shown.length === 0) return;
      ev.preventDefault();
      if (selectedIndex < 0) selectedIndex = ev.key === 'ArrowDown' ? 0 : shown.length - 1;
      else {
        const step = ev.key === 'ArrowDown' ? 1 : -1;
        selectedIndex = (selectedIndex + step + shown.length) % shown.length;
      }
      renderList();
      const item = panel.querySelectorAll('.item')[selectedIndex] as HTMLElement | undefined;
      item?.scrollIntoView?.({ block: 'nearest' });
    }
  });
  panel.appendChild(search);
  panel.appendChild(list);

  renderList();
  // Prêt à taper : c'est le but du champ (recherche immédiate).
  search.focus();
}

/** Entrées actuellement affichables selon la requête et le dépliage. */
function shownEntries(): KdbxEntry[] {
  const state = panelState;
  if (!state) return [];
  const all = [...state.matched, ...state.others];
  if (state.query.trim()) return filterEntries(all, state.query);
  return state.showAll ? all : state.matched.slice();
}

/** (Re)dessine la liste des entrées et le bouton « Afficher toutes ». */
function renderList(): void {
  const state = panelState;
  if (!state) return;
  const list = state.list;
  const more = panel.querySelector('.more');
  if (more) more.remove();
  list.innerHTML = '';

  const searching = state.query.trim().length > 0;
  const shown = shownEntries();

  if (shown.length === 0) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    if (searching) empty.textContent = t('noSearchResult', 'Aucune entrée ne correspond.');
    else if (state.matched.length === 0 && state.others.length === 0)
      empty.textContent = t('emptyVault', 'Coffre vide.');
    else empty.textContent = t('noMatchForSite', 'Aucune entrée pour ce site.');
    list.appendChild(empty);
  }

  shown.forEach((entry, index) => {
    const item = makeItem(entry);
    if (index === selectedIndex) item.classList.add('sel');
    list.appendChild(item);
  });

  // Le dépliage n'a plus de sens quand on cherche : tout est déjà filtré.
  if (!searching && !state.showAll && state.others.length > 0) {
    const showAll = document.createElement('button');
    showAll.className = 'more';
    showAll.textContent = `${t('showAllEntries', 'Afficher toutes les entrées')} (${state.others.length})`;
    showAll.addEventListener('click', () => {
      if (!panelState) return;
      panelState.showAll = true;
      renderList();
    });
    panel.appendChild(showAll);
  }
}

/**
 * Remplit un champ en utilisant le setteur natif de la valeur : compatible
 * avec React / Vue / Angular, qui suivent la valeur via leur propre handler
 * (l'assignation directe `el.value = …` ne déclenche pas leur état).
 */
function setField(el: HTMLInputElement, value: string): void {
  const proto =
    el instanceof HTMLTextAreaElement
      ? HTMLTextAreaElement.prototype
      : HTMLInputElement.prototype;
  const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
  if (setter) setter.call(el, value);
  else el.value = value;
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
}

/**
 * Remplit le formulaire. Renvoie `false` si aucun formulaire n'est présent.
 *
 * `onlyEmpty` : mode remplissage automatique — chaque champ déjà renseigné est
 * laissé tel quel. Le clic sur une entrée (choix explicite) écrase au contraire
 * ce qui est là, comme avant.
 */
function fillForm(entry: KdbxEntry, onlyEmpty = false): boolean {
  // Re-détecte le formulaire au moment du remplissage (SPA : la page peut
  // avoir changé depuis l'affichage du badge).
  const form = findLoginForm() ?? currentForm;
  if (!form) return false;
  if (entry.username && form.user && (!onlyEmpty || !form.user.value)) {
    setField(form.user, entry.username);
  }
  if (form.pass && (!onlyEmpty || !form.pass.value)) {
    setField(form.pass, entry.password);
  }
  hidePanel();
  // Retient l'entrée utilisée pour le raccourci clavier (URL + identifiant
  // seulement : le mot de passe ne quitte jamais le background).
  void sendRequest({ type: 'NOTE_USED', username: entry.username, url: entry.url });
  return true;
}

async function showPanel(): Promise<void> {
  // Re-détecte le formulaire (SPA) avant d'afficher le panneau.
  currentForm = findLoginForm();
  if (!currentForm) {
    refreshBadge();
    return;
  }
  badge.style.display = 'none';
  panel.style.display = 'block';
  panel.innerHTML = '';

  const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
  // Coffre verrouillé entre-temps : on renvoie le badge.
  if (!resp || (resp.entries.length === 0 && (await isLocked()))) {
    hidePanel();
    return;
  }
  renderPanel(partitionEntries(resp.entries, PAGE_URL));
}

function hidePanel(): void {
  panel.style.display = 'none';
  panelState = null;
  selectedIndex = -1;
  if (isPrimaryFrame) badge.style.display = 'flex';
}

async function isLocked(): Promise<boolean> {
  const resp = await sendRequest<{ open: boolean }>({ type: 'GET_STATE' });
  return !resp?.open;
}

badge.addEventListener('click', () => void showPanel());
document.addEventListener(
  'click',
  (e) => {
    // Cliquer hors du widget referme le panneau.
    if (panel.style.display === 'block' && !host.contains(e.target as Node)) {
      hidePanel();
    }
  },
  true,
);

// ─── Remplissage automatique (opt-in) ────────────────────────────────────────

async function loadSettings(): Promise<void> {
  try {
    const stored = await browser.storage.local.get(AUTOFILL_KEY);
    autofillEnabled = stored[AUTOFILL_KEY] === true;
  } catch {
    autofillEnabled = false;
  }
}

browser.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !(AUTOFILL_KEY in changes)) return;
  autofillEnabled = changes[AUTOFILL_KEY]?.newValue === true;
  if (autofillEnabled) {
    autofillTriedFor = null;
    usernameFilledFor = null;
    void tryAutofill();
  }
});

/**
 * Remplit l'entrée correspondant à l'URL de la page, si l'utilisateur a activé
 * l'option. Une tentative par URL : une SPA qui passe de « / » à "/login"
 * déclenche une nouvelle tentative, la même page n'est jamais remplie deux
 * fois. Tant que le coffre est verrouillé on retente au plus toutes les 5 s
 * (l'utilisateur peut le déverrouiller sans recharger la page).
 *
 * Cas « identifiant seul » (connexion en deux temps) : l'identifiant est rempli
 * une fois, sans marquer l'URL comme traitée — quand le champ mot de passe
 * apparaît, l'observation du DOM relance `tryAutofill` et le mot de passe est
 * rempli à son tour.
 */
async function tryAutofill(): Promise<void> {
  if (autofillInFlight) return;
  if (!autofillEnabled || !isPrimaryFrame) return;
  if (Date.now() < autofillRetryAfter) return;
  // Raccourci : inutile d'interroger le background pour une URL déjà traitée.
  if (autofillTriedFor === PAGE_URL) return;

  const form = findLoginForm();
  // Garde-fou bon marché avant l'IPC : rien de vide → rien à remplir (une
  // saisie en cours n'est jamais écrasée).
  if (!form || (form.pass ? !!form.pass.value : !!form.user?.value)) return;
  // Étape « identifiant seul » déjà servie pour cette URL : on attend que le
  // champ mot de passe apparaisse (pas de re-remplissage si la page vide le
  // champ, sinon on se battrait avec le site).
  if (!form.pass && usernameFilledFor === PAGE_URL) return;

  autofillInFlight = true;
  try {
    const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
    if (!resp) return; // background indisponible : on retentera
    // Correspondance sur l'URL de cette frame (cf. `PAGE_URL`).
    if (autofillTriedFor === PAGE_URL) return;

    if (resp.entries.length === 0) {
      // Coffre vide (rien à faire) ou verrouillé (on retentera plus tard).
      if (await isLocked()) autofillRetryAfter = Date.now() + LOCKED_RETRY_MS;
      else autofillTriedFor = PAGE_URL;
      return;
    }

    const stillThere = findLoginForm();
    const entry = pickAutofill(resp.entries, PAGE_URL);
    const targets = stillThere ? fillTargets(stillThere, entry) : NO_TARGET;
    const ctx = {
      enabled: autofillEnabled,
      primaryFrame: isPrimaryFrame,
      alreadyFilled: false,
      fieldsEmpty: targets.user || targets.pass,
      entry,
    };
    if (!entry || !shouldAutofill(ctx)) {
      // Rien à remplir (aucune correspondance, ou saisie en cours : identifiant
      // déjà renseigné différemment) : terminal, sinon chaque mutation du DOM
      // relancerait un GET_ENTRIES.
      autofillTriedFor = PAGE_URL;
      return;
    }
    fillForm(entry, true);
    flashFilled();
    if (stillThere?.pass) {
      autofillTriedFor = PAGE_URL; // terminé : mot de passe rempli
    } else {
      // Identifiant seul : une nouvelle tentative aura lieu quand le mot de
      // passe apparaîtra, plus loin dans la même page.
      usernameFilledFor = PAGE_URL;
    }
  } finally {
    autofillInFlight = false;
  }
}

// ─── Messages du background (sonde de frame, raccourci clavier) ──────────────

browser.runtime.onMessage.addListener(
  (
    rawMsg: unknown,
  ): Promise<ContentFormResponse> | undefined => {
    const msg = rawMsg as ContentMsg;
    switch (msg?.type) {
      // Sonde envoyée par une sous-frame via le background : cette frame a-t-elle
      // un formulaire ? (réponse synchrone, aucun accès au coffre)
      case 'PING_FORM':
        return Promise.resolve({ hasForm: !!findLoginForm() });

      // Raccourci clavier : le background diffuse l'entrée à toutes les frames,
      // seule la frame principale remplit — et seulement si l'entrée correspond
      // à l'URL de cette frame (le background n'a validé que l'onglet : dans une
      // iframe tierce, remplir reviendrait à donner le mot de passe à un tiers).
      case 'FILL_ENTRY':
        if (!isPrimaryFrame || !msg.entry) {
          return Promise.resolve({ filled: false });
        }
        if (!matchesUrl(msg.entry.url, PAGE_URL)) {
          return Promise.resolve({ filled: false });
        }
        return Promise.resolve({ filled: fillForm(msg.entry) });

      default:
        return undefined;
    }
  },
);

// ─── Initialisation ──────────────────────────────────────────────────────────

/**
 * Affiche/masque le badge selon la présence d'un formulaire de connexion.
 * Appelé au démarrage et à chaque changement de DOM observé (les SPA
 * changent de page sans rechargement : le formulaire peut apparaître ou
 * disparaître — voir `startObserving`).
 */
function refreshBadge(): void {
  if (!document.body) return; // document sans <body> (XML, about:…)
  const form = findLoginForm();
  currentForm = form;
  if (form && isPrimaryFrame) {
    if (!document.body.contains(host)) {
      document.body.appendChild(host);
    }
    host.style.display = 'block';
    void tryAutofill();
  } else {
    if (document.body.contains(host)) host.style.display = 'none';
  }
}

// ─── Observation du DOM (SPA) ────────────────────────────────────────────────

/**
 * Détection du formulaire via MutationObserver plutôt que par polling :
 * réagit aux ajouts/retraits de nœuds et aux changements de `type`
 * (les SPA ajoutent/retirent des champs sans rechargement de page).
 *
 * Throttlé (trailing edge) : sur une page très active, `refreshBadge` est
 * appelé au plus une fois par 150 ms — pas d'appel par tick comme avec un
 * setInterval, et aucune latence au-delà de 150 ms.
 */
let refreshTimer: number | undefined;
function scheduleRefresh(): void {
  if (refreshTimer !== undefined) return;
  refreshTimer = window.setTimeout(() => {
    refreshTimer = undefined;
    refreshBadge();
  }, 150);
}

function startObserving(): void {
  // documentElement (jamais remplacé) plutôt que body : couvre tout le
  // document et survit aux SPA qui réécrivent le <body>.
  const observer = new MutationObserver(scheduleRefresh);
  observer.observe(document.documentElement, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ['type'],
  });
}

async function init(): Promise<void> {
  await loadSettings();

  // Sous-frame : le badge n'apparaît que si la frame du haut n'a pas déjà un
  // formulaire (sinon deux badges se superposeraient sur la même page).
  if (!IS_TOP_FRAME) {
    const resp = await sendRequest<TopFrameHasFormResponse>({
      type: 'TOP_FRAME_HAS_FORM',
    });
    isPrimaryFrame = !resp?.hasForm;
  }

  refreshBadge();
  startObserving();
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', () => void init(), { once: true });
} else {
  void init();
}
