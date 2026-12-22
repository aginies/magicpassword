/**
 * Content script : détection des formulaires de connexion + remplissage.
 *
 * Détection (dans cet ordre) :
 * - un champ mot de passe — `type=password`, `autocomplete=current-password` ou
 *   `type=text` masqué par `-webkit-text-security` ;
 * - à défaut, un champ « identifiant seul » (étape 1 d'une connexion en deux
 *   temps : le mot de passe n'est pas encore dans le DOM) ;
 * - et en parallèle un champ de code à usage unique (`one-time-code`).
 *
 * Ce qui n'est jamais rempli :
 * - un champ non affiché — `display:none`, `visibility:hidden`, `opacity:0`,
 *   hors écran à gauche/haut (honeypot classique), ou dans une iframe non
 *   rendue : remplir le premier champ trouvé reviendrait à livrer le mot de
 *   passe à la page sans que l'utilisateur voie quoi que ce soit ;
 * - un champ de **création** de mot de passe (`autocomplete=new-password` :
 *   inscription, changement de mot de passe) ;
 * - un champ désactivé ou en lecture seule.
 *
 * La détection traverse les **shadow roots ouverts** : les formulaires en web
 * components sont invisibles pour `document.querySelectorAll`, donc pour la
 * plupart des gestionnaires de mots de passe.
 *
 * - Affiche un badge flottant (Shadow DOM fermé, isolé du CSS de la page).
 * - Sur clic : liste d'abord les entrées du coffre dont l'URL correspond à la
 *   page, les autres derrière « Afficher toutes les entrées », puis remplit le
 *   formulaire au choix de l'utilisateur — et le code TOTP de l'entrée quand un
 *   champ de code est présent.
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
 * Aucune donnée n'est stockée ici : les entrées viennent du background,
 * **filtrées par lui sur l'URL de cette frame** (`sender.url`). Le reste du
 * coffre n'est demandé (`GET_ALL_ENTRIES`) que sur action explicite : clic sur
 * « Afficher toutes les entrées » ou recherche dans le panneau.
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
  orderMatched,
  partitionEntries,
  pickAutofill,
  shouldAutofill,
  type EntryPartition,
  type LastUsedBySite,
} from './autofill.js';
import { entryTypeMeta } from './entry_type.js';
import { generatePassword } from './generate.js';
import { t } from './i18n.js';
import { filterEntries } from './search.js';
import { otpFromEntry, totpCodeAt, totpSecondsLeft } from './totp.js';
import browser from './browser.js';
import { matchesUrl, parseUrl } from './url_match.js';
import { sha256 } from './crypto/hash.js';

/** Réglage utilisateur : remplissage automatique (désactivé par défaut). */
const AUTOFILL_KEY = 'autofillOnLoad';
/**
 * Clé `storage.local` de l'historique « dernière entrée par site » (écrit par
 * le background, lu ici pour l'autofill et l'ordre du panneau).
 */
const LAST_USED_SITE_KEY = 'lastUsedBySite';
/** Clé `storage.local` de la position du badge (déplacement par glisser). */
const BADGE_POS_KEY = 'badgePosition';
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
/**
 * Dernière entrée utilisée par site (lue depuis `storage.local`, mise à jour
 * par le background à chaque remplissage). Sur un site à plusieurs comptes,
 * la plus récente d'abord — autofill et panneau.
 */
let lastUsedBySite: LastUsedBySite | null = null;

// ─── Détection du formulaire ─────────────────────────────────────────────────

interface LoginForm {
  user: HTMLInputElement | null;
  /** `null` = étape « identifiant seul » : le mot de passe n'est pas encore là. */
  pass: HTMLInputElement | null;
}

// ─── Primitives DOM (traversée des shadow roots, visibilité actée) ─────────────

/**
 * Racines ombrées ouvertes déjà découvertes (le document n'y est pas).
 *
 * Un gestionnaire de mots de passe doit voir les formulaires construits en web
 * components : `document.querySelectorAll` s'arrête au host, les champs vivent
 * dans `host.shadowRoot`. On garde donc la liste des racines rencontrées et on
 * interroge chacune nativement — au lieu de parcourir l'arbre à la main à
 * chaque rafraîchissement (`attachShadow({mode:'closed'})` reste inaccessible :
 * c'est justement le mode du badge, qui ne doit pas être atteignable par la
 * page).
 */
const shadowRoots = new Set<ShadowRoot>();

/**
 * Enregistre les racines ombrées **nouvelles** sous [root] (parcours natif,
 * donc bien plus rapide qu'une récursion JS sur les enfants) et observe
 * chacune pour capter ses mutations.
 *
 * Appelé au démarrage, puis à chaque rafraîchissement demandé par une mutation
 * du DOM : une racine apparue tard (composant « upgradé » par un framework) est
 * donc vue au plus en 150 ms.
 */
function discoverShadowRoots(root: ParentNode = document): void {
  const queue: ParentNode[] = [root];
  while (queue.length) {
    const current = queue.pop() as ParentNode;
    for (const el of current.querySelectorAll('*')) {
      const shadow = (el as Element & { shadowRoot?: ShadowRoot | null }).shadowRoot;
      if (!shadow || shadowRoots.has(shadow)) continue;
      shadowRoots.add(shadow);
      observeRoot(shadow);
      queue.push(shadow);
    }
  }
  // Les racines dont le host a quitté le document ne servent plus à rien :
  // sans cette purge, la liste grandirait à chaque navigation de SPA.
  for (const shadow of shadowRoots) {
    if (!shadow.host.isConnected) shadowRoots.delete(shadow);
  }
}

/**
 * Tous les `<input>` de la page, racines ombrées comprises.
 *
 * Une seule passe par rafraîchissement : `findLoginForm`, `findOtpField` et
 * `findNewPasswordFields` reçoivent la liste au lieu d'en refaire chacun une.
 */
function allInputs(): HTMLInputElement[] {
  const out = Array.from(document.querySelectorAll('input')) as HTMLInputElement[];
  for (const shadow of shadowRoots) {
    out.push(...(Array.from(shadow.querySelectorAll('input')) as HTMLInputElement[]));
  }
  return out;
}

/** Jetons de l'attribut `autocomplete` (`username`, `current-password`, …). */
function autocompleteTokens(el: Element): string[] {
  return (el.getAttribute('autocomplete') ?? '')
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean);
}

/** Le champ est déclaré comme identifiant de connexion par le site. */
function hasUsernameToken(el: Element): boolean {
  return autocompleteTokens(el).includes('username');
}

/**
 * Le site déclare ce champ comme un **nouveau** mot de passe (inscription,
 * changement de mot de passe). On n'y écrit jamais une entrée du coffre :
 * envoyer le mot de passe existant dans « choisissez un mot de passe » échoue
 * à coup sûr, et le remplit dans un champ que la page compare ensuite à sa
 * confirmation.
 */
function isNewPasswordField(el: Element): boolean {
  return autocompleteTokens(el).includes('new-password');
}

/**
 * Champs de **création** de mot de passe remplissables (inscription,
 * changement de mot de passe).
 *
 * Deux signaux : `autocomplete=new-password` (le site le déclare) ou un
 * nom/id/placeholder évocateur (`new_password`, `confirm_password`,
 * `retype`, `repeat`…). Seuls les champs mot de passe sont considérés : un
 * `confirm_email` n'est jamais un mot de passe.
 *
 * Sert à la ligne « Générer et remplir » du panneau : on y propose un mot de
 * passe **nouveau** (jamais un mot de passe existant du coffre — voir
 * [isNewPasswordField]).
 */
function findNewPasswordFields(
  inputs: readonly HTMLInputElement[] = allInputs(),
): HTMLInputElement[] {
  const out: HTMLInputElement[] = [];
  for (const el of inputs) {
    if (!isPasswordLike(el)) continue;
    const declared = isNewPasswordField(el);
    const named = /new[-_]?pass|confirm|re-?type|repeat/i.test(
      `${el.name} ${el.id} ${el.placeholder}`,
    );
    if ((declared || named) && isFillable(el)) out.push(el);
  }
  return out;
}

/**
 * Le champ est masqué par CSS alors que `type` vaut `text`.
 *
 * Beaucoup de banques et de SPA n'utilisent pas `type=password` (il déclenche
 * les gestionnaires natifs) et masquent avec `-webkit-text-security: disc`. Sans
 * cette détection, aucun badge n'apparaît sur ces pages.
 */
function maskedByStyle(el: HTMLInputElement): boolean {
  const view = (el.ownerDocument as Document | null)?.defaultView as
    | (Window & typeof globalThis)
    | null
    | undefined;
  const compute = view?.getComputedStyle;
  if (typeof compute !== 'function') return false;
  try {
    const style = compute.call(view, el) as CSSStyleDeclaration & {
      webkitTextSecurity?: string;
    };
    const value = String(
      style.webkitTextSecurity ?? style.getPropertyValue?.('-webkit-text-security') ?? '',
    )
      .trim()
      .toLowerCase();
    return value !== '' && value !== 'none';
  } catch {
    return false;
  }
}

/**
 * Champ qui contient un mot de passe, quelle que soit sa déclaration :
 * `type=password` (le cas normal), `autocomplete=current-password` (le site
 * l'affirme), ou `type=text` masqué par CSS.
 */
function isPasswordLike(el: HTMLInputElement): boolean {
  const type = (el.type || '').toLowerCase();
  if (type === 'password') return true;
  if (type !== 'text' && type !== '') return false;
  if (autocompleteTokens(el).includes('current-password')) return true;
  return maskedByStyle(el);
}

/**
 * L'élément est réellement affiché : c'est la seule protection contre le
 * formulaire « honeypot ».
 *
 * Un site peut poser `<input type=password style="position:absolute;left:-9999px">`
 * **avant** le vrai champ : remplir le premier trouvé reviendrait à livrer le
 * mot de passe à la page sans que l'utilisateur voie rien (et à remplir un champ
 * qu'il ne peut pas corriger). On exige donc :
 * - `checkVisibility` quand il existe (couvre `display:none`,
 *   `visibility:hidden`, `opacity:0`, `content-visibility:hidden`) ;
 * - des rectangles de rendu (un champ dans une iframe non rendue n'en a pas) ;
 * - un rectangle non dégénéré et pas entièrement hors écran à gauche/haut.
 *
 * Un champ sous la ligne de flottaison est valide (l'utilisateur fait défiler) :
 * seules les positions **négatives** sont refusées.
 */
function isRendered(el: Element): boolean {
  const anyEl = el as Element & {
    checkVisibility?: (options?: {
      checkOpacity?: boolean;
      checkVisibilityCSS?: boolean;
    }) => boolean;
  };
  if (typeof anyEl.checkVisibility === 'function') {
    try {
      if (!anyEl.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) {
        return false;
      }
    } catch {
      // Options non supportées (versions anciennes) : on garde les rectangles.
    }
  }
  // Hors navigateur (tests linkedom) : pas de layout, on ne filtre pas.
  if (typeof el.getClientRects !== 'function') return true;
  const rects = el.getClientRects();
  if (rects.length === 0) return false;
  const rect = rects[0];
  if (rect.width <= 1 && rect.height <= 1) return false;
  return rect.left + rect.width > 0 && rect.top + rect.height > 0;
}

/** Le remplissage peut-il écrire dans ce champ (affiché, actif, modifiable) ? */
function isFillable(el: HTMLInputElement): boolean {
  return !el.disabled && !el.readOnly && isRendered(el);
}

/** Trouve le champ utilisateur le plus proche d'un champ mot de passe. */
function findUsernameField(
  pass: HTMLInputElement,
  inputs: readonly HTMLInputElement[] = allInputs(),
): HTMLInputElement | null {
  const candidates = inputs.filter(
    (el) =>
      IDENTIFIER_TYPES.includes((el.type || 'text').toLowerCase()) &&
      !isPasswordLike(el) &&
      !el.readOnly &&
      !el.disabled &&
      isRendered(el),
  );

  // 1) Le champ déclaré comme identifiant de connexion (`autocomplete=username`),
  //    dans le même <form> d'abord.
  const form = pass.closest('form');
  const sameForm = form ? candidates.filter((c) => c.closest('form') === form) : [];
  const explicit = (list: HTMLInputElement[]) => list.find(hasUsernameToken);

  // 2) À défaut, même <form> que le mot de passe, avec un nom/id évocateur.
  const byName = (list: HTMLInputElement[]) =>
    list.find((c) =>
      /user|login|ident|email|mail|name|account|nom|identifiant/i.test(
        `${c.name} ${c.id}`,
      ),
    );

  const named = explicit(sameForm) ?? explicit(candidates) ?? byName(sameForm) ?? byName(candidates);
  if (named) return named;

  // 3) Sinon, le champ texte le plus proche AVANT le mot de passe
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
function findIdentifierField(inputs: readonly HTMLInputElement[]): HTMLInputElement | null {
  const candidates = inputs.filter((el) => {
    const type = (el.type || 'text').toLowerCase();
    if (!IDENTIFIER_TYPES.includes(type)) return false;
    if (el.readOnly || el.disabled) return false;
    // Un mot de passe masqué en CSS (`type=text` + `-webkit-text-security`) ne
    // doit jamais être pris pour un identifiant : ce serait écrire le mot de
    // passe dans le champ « utilisateur ».
    return !isPasswordLike(el);
  });

  const explicit = candidates.find((el) => hasUsernameToken(el) && isRendered(el));
  if (explicit) return explicit;

  return (
    candidates.find((el) => {
      if (!IDENTIFIER_NAME.test(`${el.name} ${el.id}`)) return false;
      const form = el.closest('form');
      if (!form || !looksLikeLoginForm(form)) return false;
      return isRendered(el);
    }) ?? null
  );
}

function findLoginForm(
  inputs: readonly HTMLInputElement[] = allInputs(),
): LoginForm | null {
  // 1) Champ mot de passe réellement remplissable. Sont écartés : les champs
  //    masqués (honeypot, modale fermée — le badge reviendra à l'ouverture via
  //    l'observateur), les champs désactivés/lecture seule, et les champs de
  //    **création** de mot de passe (`autocomplete=new-password` : inscription,
  //    changement de mot de passe — on n'y verse jamais le mot de passe existant).
  for (const el of inputs) {
    if (!isPasswordLike(el)) continue;
    if (isNewPasswordField(el)) continue;
    if (!isFillable(el)) continue;
    return { user: findUsernameField(el), pass: el };
  }

  // 2) Étape « identifiant seul » : on ne remplit que le champ utilisateur.
  const user = findIdentifierField(inputs);
  return user ? { user, pass: null } : null;
}

/**
 * La page a-t-elle quelque chose à remplir (formulaire de connexion ou champ de
 * code) ? C'est ce qui décide du badge et du remplissage automatique.
 */
function hasFillTarget(): boolean {
  const inputs = allInputs();
  return (
    !!findLoginForm(inputs) ||
    !!findOtpField(inputs) ||
    findNewPasswordFields(inputs).length > 0
  );
}

// ─── Champ de code à usage unique (2FA) ─────────────────────────────────────

/**
 * Noms de champ qui désignent un code à usage unique.
 *
 * Volontairement étroit (`\b`) : `zipcode`, `promo_code`, `coupon_code` ne
 * matchent pas — et le mot `code` seul est écarté (champ de code promo dans un
 * panier), sinon le badge apparaîtrait sur toutes les pages de commande.
 */
const OTP_NAME =
  /\b(otp|totp|2fa|mfa|passcode|one.?time|verification.?code|auth(?:entication)?.?code|security.?code|sms.?code)\b/i;

/**
 * Champ de code déclaré explicitement par le site : `autocomplete=one-time-code`.
 *
 * C'est le seul signal assez sûr pour un remplissage **automatique** : une page
 * le pose pour demander le code 2FA, point. Le type `tel`/`number` seul ne
 * suffit pas (un numéro de téléphone dans un formulaire de contact y ressemble).
 */
function findExplicitOtpField(
  inputs: readonly HTMLInputElement[] = allInputs(),
): HTMLInputElement | null {
  return (
    inputs.find(
      (el) =>
        autocompleteTokens(el).includes('one-time-code') &&
        !isPasswordLike(el) &&
        isFillable(el),
    ) ?? null
  );
}

/**
 * Champ de code à usage unique, avec un repli heuristique pour les sites qui
 * n'utilisent pas `autocomplete` (beaucoup de banques).
 *
 * Le repli exige **trois** signaux : un nom/id de code, un champ numérique
 * (`inputmode=numeric`, `type=tel`, ou 4 à 8 caractères attendus) et un
 * `<form>` autour. Sert uniquement à afficher le code dans le panneau : le
 * remplissage automatique, lui, passe par [findExplicitOtpField].
 */
function findOtpField(
  inputs: readonly HTMLInputElement[] = allInputs(),
): HTMLInputElement | null {
  const explicit = findExplicitOtpField(inputs);
  if (explicit) return explicit;
  return (
    inputs.find((el) => {
      const type = (el.type || 'text').toLowerCase();
      if (!['text', 'tel', 'number', ''].includes(type)) return false;
      if (el.readOnly || el.disabled) return false;
      if (isPasswordLike(el)) return false;
      const name = `${el.name} ${el.id}`.replace(/[_-]+/g, ' ');
      if (!OTP_NAME.test(name)) return false;
      if (!el.closest('form')) return false;
      // Attributs lus en priorité : `inputMode`/`maxLength` sont des propriétés
      // DOM absentes de certains moteurs (et de linkedom dans les tests).
      const inputMode = (el.getAttribute('inputmode') ?? el.inputMode ?? '').toLowerCase();
      const maxLength = Number(el.getAttribute('maxlength') ?? el.maxLength);
      const numeric =
        inputMode === 'numeric' ||
        type === 'tel' ||
        type === 'number' ||
        (maxLength >= 4 && maxLength <= 8);
      if (!numeric) return false;
      return isRendered(el);
    }) ?? null
  );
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
  // Le formulaire a pu changer entre la détection et le remplissage (SPA) :
  // on ne réécrit pas dans un champ devenu masqué ou verrouillé.
  if (form.pass && (!isFillable(form.pass) || isNewPasswordField(form.pass))) return NO_TARGET;
  if (form.user && !isFillable(form.user)) return NO_TARGET;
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
    /* Glisser-déposer du badge : pas de défilement ni de sélection pendant.
       (les pointerevents couvrent souris + tactile) */
    touch-action: none; -webkit-user-select: none; user-select: none;
  }
  .badge:hover { background: #334155; }
  .panel {
    position: absolute; width: 300px; background: #fff; color: #0f172a;
    border-radius: 12px; box-shadow: 0 8px 30px rgba(0,0,0,.3); overflow: hidden;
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
  .item .type { flex: none; font-size: 15px; }
  .item .fav { flex: none; color: #f59e0b; font-size: 13px; }
  .empty { padding: 16px 14px; font-size: 13px; color: #64748b; text-align: center; }
  .more {
    display: block; width: 100%; border: none; background: #f8fafc; color: #0369a1;
    padding: 10px 14px; font-size: 12px; font-weight: 600; cursor: pointer;
    border-top: 1px solid #f1f5f9; text-align: left;
  }
  .more:hover { background: #f1f5f9; }
  .otp {
    display: flex; align-items: center; justify-content: space-between; gap: 8px;
    width: 100%; border: none; border-bottom: 1px solid #e2e8f0; background: #f0fdf4;
    padding: 10px 14px; font-size: 13px; font-weight: 600; color: #065f46;
    cursor: pointer; text-align: left;
  }
  .otp:hover { background: #dcfce7; }
  .otp code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 15px; letter-spacing: 1px; }
  .otp .left { display: flex; align-items: center; gap: 8px; min-width: 0; }
  .otp .count { font-size: 11px; font-weight: 500; color: #047857; }
  .gen { background: #eff6ff; color: #1e40af; }
  .gen:hover { background: #dbeafe; }
  /* Confirmation « remplir une entrée d'un autre site » : couvre le panneau
     (opaque) jusqu'au choix explicite — Annuler ou Remplir quand même. */
  .confirm-fill {
    position: absolute; inset: 0; background: #fff; padding: 16px;
    display: flex; flex-direction: column; gap: 12px; font-size: 13px;
  }
  .confirm-fill p { margin: 0; line-height: 1.5; }
  .confirm-fill .actions { display: flex; gap: 8px; justify-content: flex-end; margin-top: auto; }
  .confirm-fill button {
    border: none; border-radius: 8px; padding: 8px 12px;
    font-size: 13px; font-weight: 600; cursor: pointer;
  }
  .confirm-fill .danger { background: #b91c1c; color: #fff; }
  .confirm-fill .danger:hover { background: #991b1b; }
  .confirm-fill .cancel { background: #e2e8f0; color: #0f172a; }
  .confirm-fill .cancel:hover { background: #cbd5e1; }
`;
shadow.appendChild(style);

const badge = document.createElement('button');
badge.className = 'badge';
badge.title = t('badgeDragHint', 'Glisser pour déplacer · double-clic pour réinitialiser');
const badgeIcon = document.createElement('span');
badgeIcon.textContent = '🔑';
const badgeLabel = document.createElement('span');
badgeLabel.textContent = 'MagicPassword';
badge.append(badgeIcon, badgeLabel);
shadow.appendChild(badge);

// ─── Position du badge (déplacement par glisser) ────────────────────────────

/**
 * Position du badge en pixels depuis le coin haut-gauche du viewport.
 * `null` = position par défaut (bas-droite, définie dans le CSS du host).
 * Persistée dans `storage.local` (clé [BADGE_POS_KEY]).
 */
let badgePos: { x: number; y: number } | null = null;
/**
 * Clic suivant un glisser : à ignorer. Le navigateur émet un `click` après un
 * `pointerup` sur le même élément — sans ce drapeau, un glisser ouvrirait le
 * panneau en fin de déplacement.
 */
let suppressBadgeClick = false;
/** État du glisser en cours (ou `null` si le badge n'est pas saisi). */
let badgeDrag: {
  startX: number;
  startY: number;
  origX: number;
  origY: number;
  moved: boolean;
} | null = null;

/** Taille du viewport (les tests linkedom n'ont pas de layout). */
function viewportSize(): { w: number; h: number } {
  return {
    w: window.innerWidth || document.documentElement.clientWidth || 1024,
    h: window.innerHeight || document.documentElement.clientHeight || 768,
  };
}

/** Position bornée au viewport (le badge ne sort jamais de l'écran). */
function clampBadgePos(p: { x: number; y: number }): { x: number; y: number } {
  const { w, h } = viewportSize();
  const bw = badge.offsetWidth || 140;
  const bh = badge.offsetHeight || 40;
  return {
    x: Math.min(Math.max(0, p.x), Math.max(0, w - bw)),
    y: Math.min(Math.max(0, p.y), Math.max(0, h - bh)),
  };
}

/** Applique [badgePos] au host (ou restaure la position par défaut). */
function applyBadgePos(): void {
  if (badgePos) {
    const p = clampBadgePos(badgePos);
    host.style.left = `${p.x}px`;
    host.style.top = `${p.y}px`;
    host.style.right = 'auto';
    host.style.bottom = 'auto';
  } else {
    host.style.left = '';
    host.style.top = '';
    host.style.right = '';
    host.style.bottom = '';
  }
}

/**
 * Place le panneau autour du badge sans jamais sortir du viewport :
 * en dessous s'il y a de la place, sinon au-dessus ; même chose en
 * horizontal. (Le panneau est `position: absolute` dans le host.)
 */
function positionPanel(): void {
  const rect = host.getBoundingClientRect();
  const { w, h } = viewportSize();
  const pw = panel.offsetWidth || 300;
  const ph = panel.offsetHeight || 300;
  const right = w - rect.left >= pw + 12;
  const below = h - rect.bottom >= ph + 12;
  panel.style.left = right ? '0' : 'auto';
  panel.style.right = right ? 'auto' : '0';
  panel.style.top = below ? 'calc(100% + 8px)' : 'auto';
  panel.style.bottom = below ? 'auto' : 'calc(100% + 8px)';
}

// Glisser-déposer du badge : pointerdown sur le badge, puis pointermove/up au
// niveau du document (le curseur peut sortir du badge pendant le déplacement).
badge.addEventListener('pointerdown', (e: PointerEvent) => {
  const rect = host.getBoundingClientRect();
  badgeDrag = {
    startX: e.clientX,
    startY: e.clientY,
    origX: rect.left,
    origY: rect.top,
    moved: false,
  };
  // Pas de sélection de texte ni de défilement pendant le glisser.
  e.preventDefault();
});

document.addEventListener('pointermove', (e: PointerEvent) => {
  if (!badgeDrag) return;
  const dx = e.clientX - badgeDrag.startX;
  const dy = e.clientY - badgeDrag.startY;
  // Seuil : un clic ne se transforme pas en glisser au moindre tremblement.
  if (!badgeDrag.moved && Math.abs(dx) + Math.abs(dy) < 5) return;
  badgeDrag.moved = true;
  badgePos = clampBadgePos({ x: badgeDrag.origX + dx, y: badgeDrag.origY + dy });
  applyBadgePos();
});

document.addEventListener('pointerup', () => {
  if (!badgeDrag) return;
  if (badgeDrag.moved) {
    suppressBadgeClick = true; // le `click` suivant est l'écho du glisser
    void browser.storage.local.set({ [BADGE_POS_KEY]: badgePos }).catch(() => {});
  }
  badgeDrag = null;
});

// Double-clic : retour à la position par défaut (bas-droite).
badge.addEventListener('dblclick', () => {
  badgePos = null;
  void browser.storage.local.remove(BADGE_POS_KEY).catch(() => {});
  applyBadgePos();
});

// Redimensionnement du viewport : on reborne le badge (et le panneau ouvert).
window.addEventListener('resize', () => {
  if (badgePos) applyBadgePos();
  if (panel.style.display === 'block') positionPanel();
});

const panel = document.createElement('div');
panel.className = 'panel';
panel.style.display = 'none';
shadow.appendChild(panel);

let currentForm: LoginForm | null = null;

/// Le badge est-il actuellement affiché ? Sert à la sortie rapide de
/// `refreshBadge` (une SPA mutte le DOM à chaque frappe).
let badgeShown = false;
let flashTimer: number | undefined;

/**
 * État du panneau : entrées du site, autres entrées, requête de recherche et
 * dépliage de « Afficher toutes les entrées ».
 */
interface PanelState {
  matched: KdbxEntry[];
  /**
   * Autres entrées du coffre : `null` = pas encore demandées. Elles ne
   * transitent vers cette frame que sur action explicite de l'utilisateur
   * (« Afficher toutes les entrées » ou recherche) — jamais passivement.
   */
  others: KdbxEntry[] | null;
  /** Nombre d'autres entrées (connu dès `GET_ENTRIES`, sans les charger). */
  othersCount: number;
  query: string;
  showAll: boolean;
  /** Conteneur des entrées (redessiné à chaque frappe). */
  list: HTMLElement;
}

let panelState: PanelState | null = null;
/** Entrée surlignée au clavier (flèches) ; -1 = aucune. */
let selectedIndex = -1;
/** Entrée dont le code 2FA est proposé au-dessus de la liste. */
let otpEntry: KdbxEntry | null = null;
/** Compte à rebours du code affiché (nettoyé à la fermeture du panneau). */
let otpTimer: number | undefined;

/** Arrête le compte à rebours du code 2FA (sinon il tick dans le vide). */
function clearOtpTimer(): void {
  if (otpTimer !== undefined) window.clearInterval(otpTimer);
  otpTimer = undefined;
}

/** Code groupé par trois chiffres : `123 456` se lit plus vite que `123456`. */
function groupCode(code: string): string {
  return code.replace(/(\d{3})(?=\d)/g, '$1 ');
}

/**
 * Remplit le champ de code à usage unique avec le code courant de l'entrée.
 *
 * `onlyEmpty` vient du remplissage automatique : il ne remplace jamais un code
 * déjà tapé (le code a une durée de vie de 30 s, un code saisi à la main peut
 * être le bon) et se limite au signal explicite `autocomplete=one-time-code`.
 * Le clic sur une entrée, lui, écrase un code périmé.
 */
function fillOtpField(entry: KdbxEntry, onlyEmpty = false): boolean {
  const config = otpFromEntry(entry);
  if (!config) return false;
  const field = onlyEmpty ? findExplicitOtpField() : findOtpField();
  if (!field) return false;
  if (onlyEmpty && field.value) return false;
  setField(field, totpCodeAt(config, Math.floor(Date.now() / 1000)));
  return true;
}

/** Retour visuel après une action du panneau (2,5 s). */
function flashBadge(label: string): void {
  if (flashTimer !== undefined) clearTimeout(flashTimer);
  badgeLabel.textContent = `✓ ${label}`;
  flashTimer = window.setTimeout(() => {
    flashTimer = undefined;
    badgeLabel.textContent = 'MagicPassword';
  }, 2500);
}

/** Retour visuel après remplissage automatique (2,5 s). */
function flashFilled(): void {
  flashBadge(t('badgeFilled', 'Rempli'));
}

function makeItem(entry: KdbxEntry): HTMLElement {
  const item = document.createElement('div');
  item.className = 'item';
  // Icône de type + étoile favori : même lecture que dans l'application.
  const meta = entryTypeMeta(entry.entryType);
  const icon = document.createElement('span');
  icon.className = 'type';
  icon.textContent = meta.icon;
  icon.title = t(meta.labelKey, meta.labelKey);
  const info = document.createElement('div');
  info.style.minWidth = '0';
  const title = document.createElement('div');
  title.className = 'title';
  title.textContent = entry.title || t('untitledEntry', '(sans titre)');
  const user = document.createElement('div');
  user.className = 'user';
  user.textContent = entry.username || entry.url || '';
  info.append(title, user);
  item.append(icon, info);
  if (entry.favorite) {
    const fav = document.createElement('span');
    fav.className = 'fav';
    fav.textContent = '★';
    fav.title = t('favorite', 'Favori');
    item.appendChild(fav);
  }
  item.addEventListener('click', () => {
    // Une entrée qui correspond à cette frame se remplit directement ; une
    // entrée d'un AUTRE site (liste « Afficher toutes les entrées ») exige une
    // confirmation explicite : un clic unique — éventuellement détourné par
    // une page qui superpose ses propres éléments (UI redressing) — ne doit
    // jamais envoyer les identifiants d'un site sur un autre.
    if (matchesUrl(entry.url, PAGE_URL)) fillForm(entry);
    else confirmCrossSiteFill(entry);
  });
  return item;
}

/**
 * Confirmation avant de remplir une entrée d'un autre site : un bandeau
 * opaque couvre le panneau avec le nom des deux sites et deux boutons.
 * Annuler referme le bandeau (rien n'est rempli) ; « Remplir quand même »
 * est le second geste explicite qui autorise le remplissage.
 */
function confirmCrossSiteFill(entry: KdbxEntry): void {
  const overlay = document.createElement('div');
  overlay.className = 'confirm-fill';
  const entryHost = parseUrl(entry.url)?.hostname || entry.url || '?';
  const pageHost = parseUrl(PAGE_URL)?.hostname || PAGE_URL || '?';
  const msg = document.createElement('p');
  msg.textContent = t(
    'fillMismatch',
    `Cette entrée correspond à ${entryHost}, pas à ${pageHost}. Remplir quand même ?`,
    [entryHost, pageHost],
  );
  const actions = document.createElement('div');
  actions.className = 'actions';
  const cancel = document.createElement('button');
  cancel.type = 'button';
  cancel.className = 'cancel';
  cancel.textContent = t('cancel', 'Annuler');
  cancel.addEventListener('click', () => overlay.remove());
  const confirm = document.createElement('button');
  confirm.type = 'button';
  confirm.className = 'danger';
  confirm.textContent = t('fillAnyway', 'Remplir quand même');
  confirm.addEventListener('click', () => {
    overlay.remove();
    fillForm(entry);
  });
  actions.append(cancel, confirm);
  overlay.append(msg, actions);
  panel.appendChild(overlay);
  // Le focus va sur l'action SÛRE (annuler), pas sur le remplissage.
  cancel.focus();
}

/**
 * Ligne « code de vérification » du panneau : code TOTP courant de l'entrée du
 * site, avec son compte à rebours.
 *
 * Pourquoi l'afficher et pas seulement le remplir : la moitié des sites n'a pas
 * de champ `one-time-code` reconnaissable, et un code se recopie à la main (SMS,
 * application d'authentification). L'afficher est déjà le service rendu ; le clic
 * remplit quand un champ existe.
 */
function renderOtpRow(entry: KdbxEntry | null): void {
  const config = otpFromEntry(entry);
  if (!entry || !config) return;
  otpEntry = entry;

  const row = document.createElement('button');
  row.type = 'button';
  row.className = 'otp';
  row.setAttribute('aria-label', t('otpFill', 'Remplir le code de vérification'));
  const left = document.createElement('span');
  left.className = 'left';
  const glyph = document.createElement('span');
  glyph.textContent = '🔢';
  const code = document.createElement('code');
  const count = document.createElement('span');
  count.className = 'count';
  left.append(glyph, code);
  row.append(left, count);

  const paint = (): void => {
    const now = Math.floor(Date.now() / 1000);
    code.textContent = groupCode(totpCodeAt(config, now));
    count.textContent = `${totpSecondsLeft(config, now)} s`;
  };
  paint();
  clearOtpTimer();
  otpTimer = window.setInterval(paint, 1000);

  row.addEventListener('click', () => {
    const target = otpEntry;
    if (!target) return;
    if (fillOtpField(target)) {
      flashFilled();
      hidePanel();
    }
  });

  panel.appendChild(row);
}

/**
 * Ligne « Générer et remplir » du panneau : visible quand la page expose des
 * champs de création de mot de passe (inscription, changement de mot de
 * passe).
 *
 * Le mot de passe est généré sur l'appareil (même générateur que
 * l'application, `src/generate.ts`) et versé dans **tous** les champs
 * `new-password` du formulaire (mot de passe + confirmation). Complément
 * naturel du refus d'y remplir un mot de passe existant.
 */
function renderGenerateRow(): void {
  const fields = findNewPasswordFields();
  if (fields.length === 0) return;
  const row = document.createElement('button');
  row.type = 'button';
  row.className = 'otp gen';
  row.setAttribute('aria-label', t('generateFill', 'Générer et remplir'));
  row.textContent = `🔐 ${t('generateFill', 'Générer et remplir')}`;
  row.addEventListener('click', () => {
    const pw = generatePassword();
    for (const field of fields) setField(field, pw);
    flashBadge(t('badgeGenerated', 'Généré'));
    hidePanel();
  });
  panel.appendChild(row);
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
function renderPanel({ matched, others }: EntryPartition, othersCount: number): void {
  clearOtpTimer();
  otpEntry = null;
  selectedIndex = -1;
  panel.innerHTML = '';

  const list = document.createElement('div');
  list.className = 'list';
  // Sur un site à plusieurs comptes, la dernière utilisée d'abord (l'historique
  // vient du background via `storage.local`) ; sans historique, ordre du coffre.
  const ordered = orderMatched(matched, lastUsedBySite ?? undefined);
  // Le background ne renvoie normalement que les entrées correspondantes
  // (`others` vide, `othersCount` = le reste du coffre). Si la réponse contient
  // déjà d'autres entrées, elles sont là : pas de re-demande.
  panelState = {
    matched: ordered,
    others: others.length > 0 ? others : null,
    othersCount: Math.max(othersCount, others.length),
    query: '',
    showAll: false,
    list,
  };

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
    // Chercher est une action explicite : la recherche porte alors sur tout
    // le coffre (les entrées non correspondantes sont demandées au background).
    if (search.value.trim() && !panelState.others) {
      void ensureAllEntries().then(() => {
        if (panelState) renderList();
      });
    }
  });
  search.addEventListener('keydown', (ev: KeyboardEvent) => {
    // Coupe la propagation vers les listeners de la page en phase de bulle
    // (beaucoup de sites écoutent « / », Échap, leurs raccourcis de recherche).
    // Limite connue : `keydown` est un événement « composed » — un listener de
    // la page en phase de CAPTURE au niveau du document le voit quand même
    // avant qu'il n'atteigne ce champ. Le texte de la recherche peut donc être
    // observé par la page ; les RÉSULTATS, eux, restent dans le shadow root
    // fermé (voir README, « Security »). Pour une recherche sensible sur une
    // page non fiable, préférer le popup / la fenêtre dédiée.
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

  if (findOtpField()) {
    const entry = ordered.find((e) => !!otpFromEntry(e)) ?? null;
    renderOtpRow(entry);
  }

  // Page de création de mot de passe (inscription, changement) : on propose
  // un mot de passe **nouveau** — jamais un mot de passe existant du coffre.
  renderGenerateRow();

  panel.appendChild(list);

  renderList();
  // Prêt à taper : c'est le but du champ (recherche immédiate).
  search.focus();
}

/** Entrées actuellement affichables selon la requête et le dépliage. */
function shownEntries(): KdbxEntry[] {
  const state = panelState;
  if (!state) return [];
  const all = state.others ? [...state.matched, ...state.others] : state.matched;
  if (state.query.trim()) return filterEntries(all, state.query);
  return state.showAll ? all : state.matched.slice();
}

/**
 * Charge les entrées non correspondantes — uniquement sur action explicite
 * (recherche ou « Afficher toutes les entrées »). Le background les renvoie
 * alors sans filtrage (`GET_ALL_ENTRIES`) ; on re-partitionne ici avec l'URL
 * de cette frame (défense en profondeur, même invariant que `GET_ENTRIES`).
 */
async function ensureAllEntries(): Promise<void> {
  const state = panelState;
  if (!state || state.others) return;
  const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ALL_ENTRIES' });
  if (!resp?.entries || !panelState) return;
  const part = partitionEntries(resp.entries, PAGE_URL);
  panelState.matched = orderMatched(part.matched, lastUsedBySite ?? undefined);
  panelState.others = part.others;
  panelState.othersCount = part.others.length;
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

  const othersKnown = state.others?.length ?? state.othersCount;
  if (shown.length === 0) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    if (searching) empty.textContent = t('noSearchResult', 'Aucune entrée ne correspond.');
    else if (state.matched.length === 0 && othersKnown === 0)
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
  if (!searching && !state.showAll && othersKnown > 0) {
    const showAll = document.createElement('button');
    showAll.className = 'more';
    showAll.textContent = `${t('showAllEntries', 'Afficher toutes les entrées')} (${othersKnown})`;
    showAll.addEventListener('click', () => {
      // Action explicite : c'est seulement maintenant que les autres entrées
      // transitent vers cette frame.
      void (async () => {
        await ensureAllEntries();
        if (!panelState) return;
        panelState.showAll = true;
        renderList();
      })();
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
/**
 * Remplit le formulaire. Renvoie `false` si aucun formulaire n'est présent.
 *
 * `onlyEmpty` : mode remplissage automatique — chaque champ déjà renseigné est
 * laissé tel quel. Le clic sur une entrée (choix explicite) écrase au contraire
 * ce qui est là, comme avant.
 *
 * Le champ de code (2FA) est rempli dans le même mouvement quand l'entrée a un
 * secret TOTP : la troisième étape de la connexion ne demande rien de plus à
 * l'utilisateur.
 */
function fillForm(entry: KdbxEntry, onlyEmpty = false): boolean {
  // Re-détecte le formulaire au moment du remplissage (SPA : la page peut
  // avoir changé depuis l'affichage du badge).
  const form = findLoginForm() ?? currentForm;
  let filled = false;
  if (form) {
    filled = true;
    if (entry.username && form.user && (!onlyEmpty || !form.user.value)) {
      setField(form.user, entry.username);
    }
    if (form.pass && (!onlyEmpty || !form.pass.value)) {
      setField(form.pass, entry.password);
    }
  }
  // Étape « code de vérification » : le formulaire d'identifiant/mot de passe
  // peut avoir disparu (une page ne montre que le champ de code).
  const otpFilled = fillOtpField(entry, onlyEmpty);
  if (!filled && !otpFilled) return false;
  hidePanel();
  // Retient l'entrée utilisée pour le raccourci clavier (URL + identifiant
  // seulement : le mot de passe ne quitte jamais le background).
  void sendRequest({ type: 'NOTE_USED', username: entry.username, url: entry.url });
  return true;
}

async function showPanel(): Promise<void> {
  // Re-détecte le formulaire (SPA) avant d'afficher le panneau.
  currentForm = findLoginForm();
  // Une page peut n'exposer qu'un champ de code (2FA) : le panneau reste utile.
  if (!currentForm && !findOtpField() && findNewPasswordFields().length === 0) {
    refreshBadge();
    return;
  }
  badge.style.display = 'none';
  panel.style.display = 'block';
  panel.innerHTML = '';
  positionPanel();

  const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
  // Coffre verrouillé : le clic sur le badge ouvre la fenêtre de
  // déverrouillage (saisie du mot de passe maître) — jamais un clic mort.
  // (Le background ne renvoie que les entrées correspondantes ;
  // `othersCount` compte le reste.)
  if (
    !resp ||
    (resp.entries.length === 0 && (resp.othersCount ?? 0) === 0 && (await isLocked()))
  ) {
    hidePanel();
    void sendRequest({ type: 'OPEN_UNLOCK_WINDOW' });
    return;
  }
  renderPanel(partitionEntries(resp.entries, PAGE_URL), resp.othersCount ?? 0);
}

function hidePanel(): void {
  panel.style.display = 'none';
  panelState = null;
  selectedIndex = -1;
  clearOtpTimer();
  otpEntry = null;
  if (isPrimaryFrame) badge.style.display = 'flex';
}

async function isLocked(): Promise<boolean> {
  const resp = await sendRequest<{ open: boolean }>({ type: 'GET_STATE' });
  return !resp?.open;
}

badge.addEventListener('click', () => {
  if (suppressBadgeClick) {
    suppressBadgeClick = false;
    return;
  }
  void showPanel();
});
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

// ─── Capture : « enregistrer ce login ? » ────────────────────────────────────

/**
 * Empreinte (SHA-256 hex) de la dernière capture proposée — évite de renvoyer
 * la même à chaque soumission du même formulaire.
 *
 * C'est un **hash**, pas la clé en clair : le mot de passe tapé ne doit pas
 * subsister dans une seconde variable de frame après l'envoi (il ne sert qu'à
 * la déduplication). Promesse plutôt que chaîne : deux soumissions rapprochées
 * comparent la même empreinte une fois calculée, sans double envoi.
 */
let lastCaptureKey: Promise<string> | null = null;

/** SHA-256 hex d'une chaîne (même encodage UTF-8 que le reste de l'extension). */
async function fingerprint(value: string): Promise<string> {
  const digest = await sha256(new TextEncoder().encode(value));
  let hex = '';
  for (const b of digest) hex += b.toString(16).padStart(2, '0');
  return hex;
}

/**
 * Soumission d'un formulaire de connexion → proposition d'enregistrer le login
 * tapé (bandeau « Enregistrer ce login ? » dans le popup).
 *
 * On ne capture que ce que le coffre **ne connaît pas** : si une entrée du
 * site porte déjà cet identifiant (même ou autre mot de passe), rien n'est
 * envoyé — modifier un login existant se fait depuis le popup (crayon), pas
 * par capture, pour ne pas créer de doublons. Le mot de passe tapé ne part
 * qu'au background (mémoire seule, TTL 10 min), jamais sur disque.
 */
async function maybeCaptureLogin(form: HTMLFormElement): Promise<void> {
  if (!isPrimaryFrame) return;
  // Formulaire réellement soumis = celui du formulaire ; on ignore les champs
  // de création de mot de passe (inscription / changement) : findLoginForm
  // les écarte déjà.
  const inputs = Array.from(form.querySelectorAll('input')) as HTMLInputElement[];
  const login = findLoginForm(inputs);
  if (!login?.pass) return;
  const username = (login.user?.value ?? '').trim();
  const password = login.pass.value;
  if (!username || !password) return;
  // Déduplication sur l'empreinte : le mot de passe n'est jamais conservé en
  // clair dans la frame au-delà de cet envoi.
  const keyPromise = fingerprint(
    `${location.origin}\u0000${username}\u0000${password}`,
  );
  const key = await keyPromise;
  if (lastCaptureKey && (await lastCaptureKey) === key) return;
  try {
    // Réponse déjà filtrée par le background sur l'URL de cette frame.
    const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
    const known = (resp?.entries ?? []).some(
      (e) => e.username.trim() === username,
    );
    if (known) return;
  } catch {
    return;
  }
  lastCaptureKey = keyPromise;
  const siteTitle = document.title.trim() || location.hostname;
  void sendRequest({
    type: 'CAPTURED_LOGIN',
    capture: { siteTitle, username, password, url: location.origin },
  });
}

document.addEventListener(
  'submit',
  (e) => {
    const form = e.target;
    // `tagName` (et non `instanceof`) : idiomme du fichier (`allInputs`,
    // ligne ~189) et robuste dans les contextes où `instanceof` échoue.
    if ((form as Element | null)?.tagName === 'FORM') {
      void maybeCaptureLogin(form as HTMLFormElement);
    }
  },
  true,
);

// ─── Remplissage automatique (opt-in) ────────────────────────────────────────

async function loadSettings(): Promise<void> {
  try {
    const stored = await browser.storage.local.get([
      AUTOFILL_KEY,
      LAST_USED_SITE_KEY,
      BADGE_POS_KEY,
    ]);
    autofillEnabled = stored[AUTOFILL_KEY] === true;
    lastUsedBySite = (stored[LAST_USED_SITE_KEY] as LastUsedBySite | undefined) ?? null;
    badgePos = (stored[BADGE_POS_KEY] as { x: number; y: number } | undefined) ?? null;
  } catch {
    autofillEnabled = false;
  }
}

browser.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local') return;
  if (AUTOFILL_KEY in changes) {
    autofillEnabled = changes[AUTOFILL_KEY]?.newValue === true;
    if (autofillEnabled) {
      autofillTriedFor = null;
      usernameFilledFor = null;
      void tryAutofill();
    }
  }
  if (LAST_USED_SITE_KEY in changes) {
    // L'historique a changé (remplissage dans un autre onglet) : on le prend
    // en compte sans recharger la page.
    lastUsedBySite =
      (changes[LAST_USED_SITE_KEY]?.newValue as LastUsedBySite | undefined) ?? null;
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
  // Onglet en arrière-plan / page en prérendu : le layout n'est pas fiable et
  // remplir une page que personne ne regarde n'a aucun intérêt.
  if (document.visibilityState === 'hidden') return;

  const inputs = allInputs();
  const form = findLoginForm(inputs);
  // Page « code de vérification » seule (deuxième étape d'une connexion) : le
  // formulaire d'identifiant a disparu. Seul le signal explicite
  // (`autocomplete=one-time-code`) autorise un remplissage automatique.
  const otpOnly = form ? null : findExplicitOtpField(inputs);
  if (!form && !otpOnly) return;

  // Garde-fou bon marché avant l'IPC : rien de vide → rien à remplir (une
  // saisie en cours n'est jamais écrasée).
  if (form && (form.pass ? !!form.pass.value : !!form.user?.value)) return;
  if (otpOnly?.value) return;
  // Étape « identifiant seul » déjà servie pour cette URL : on attend que le
  // champ mot de passe apparaisse (pas de re-remplissage si la page vide le
  // champ, sinon on se battrait avec le site).
  if (form && !form.pass && usernameFilledFor === PAGE_URL) return;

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
    // Sur un site à plusieurs comptes, la dernière utilisée d'abord (parité
    // avec l'ordre du panneau).
    const entry = pickAutofill(resp.entries, PAGE_URL, lastUsedBySite ?? undefined);
    const targets = stillThere ? fillTargets(stillThere, entry) : NO_TARGET;
    // Une page qui n'affiche plus que le champ de code : c'est lui la cible.
    const otpTarget = !stillThere && otpFromEntry(entry) ? findExplicitOtpField() : null;
    const ctx = {
      enabled: autofillEnabled,
      primaryFrame: isPrimaryFrame,
      alreadyFilled: false,
      fieldsEmpty: targets.user || targets.pass || (!!otpTarget && !otpTarget.value),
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
    if (stillThere?.pass || !stillThere) {
      // Mot de passe rempli, ou code de vérification rempli : terminé pour
      // cette URL (le formulaire va se soumettre).
      autofillTriedFor = PAGE_URL;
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
        return Promise.resolve({ hasForm: hasFillTarget() });

      // Raccourci clavier, phase 1 : offre **sans secret** diffusée aux frames.
      // Seule la frame principale avec un formulaire accepte ; le background
      // revalide alors l'URL de cette frame (sender.url) et lui envoie l'entrée
      // ciblée (phase 2, FILL_ENTRY). Aucun mot de passe ne traverse une frame
      // qui n'en a pas besoin.
      case 'FILL_OFFER': {
        if (!isPrimaryFrame || !msg.nonce) return undefined;
        if (!hasFillTarget()) return Promise.resolve({ accepted: false });
        return (async () => {
          const resp = await sendRequest<{ ok: boolean }>({
            type: 'FILL_ACCEPT',
            nonce: msg.nonce,
          });
          return { accepted: !!resp?.ok };
        })();
      }

      // Raccourci clavier, phase 2 : entrée envoyée à la seule frame acceptante.
      // On revérifie quand même : frame principale + correspondance d'URL avec
      // cette frame (défense en profondeur — dans une iframe tierce, remplir
      // reviendrait à donner le mot de passe à un tiers).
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
 * Affiche/masque le badge selon la présence d'un formulaire de connexion (ou
 * d'un champ de code à usage unique).
 * Appelé au démarrage et à chaque changement de DOM observé (les SPA
 * changent de page sans rechargement : le formulaire peut apparaître ou
 * disparaître — voir `startObserving`).
 *
 * Un formulaire de connexion caché (modale fermée, onglet inactif) ne compte
 * pas : le badge apparaît à l'ouverture, 150 ms plus tard, et pas avant — c'est
 * ce qui empêche de proposer un remplissage dans un champ que personne ne voit.
 */
function refreshBadge(): void {
  if (!document.body) return; // document sans <body> (XML, about:…)
  const inputs = allInputs();
  const form = findLoginForm(inputs);
  // Un champ de **création** de mot de passe compte aussi : le panneau y
  // propose de générer (jamais de remplir depuis le coffre).
  const hasTarget =
    !!form || !!findOtpField(inputs) || findNewPasswordFields(inputs).length > 0;
  const shown = hasTarget && isPrimaryFrame;
  // Sortie rapide : même cible, même formulaire, badge déjà dans le bon état.
  // Une SPA émet une mutation par frappe au clavier ; sans ce test, on
  // réécrivait le style du badge à chaque caractère saisi.
  if (
    shown === badgeShown &&
    (!shown ||
      (form?.pass === currentForm?.pass && form?.user === currentForm?.user))
  ) {
    return;
  }
  currentForm = form;
  badgeShown = shown;
  if (shown) {
    if (!document.body.contains(host)) {
      document.body.appendChild(host);
    }
    host.style.display = 'block';
    void tryAutofill();
  } else if (document.body.contains(host)) {
    host.style.display = 'none';
  }
}

// ─── Observation du DOM (SPA) ────────────────────────────────────────────────

/**
 * Détection du formulaire via MutationObserver plutôt que par polling :
 * réagit aux ajouts/retraits de nœuds et aux changements d'attributs qui
 * peuvent révéler ou masquer un formulaire (les SPA ajoutent/retirent des
 * champs, ouvrent une modale, activent un champ après hydratation…).
 *
 * `class`/`style`/`hidden` sont observés exprès : une modale de connexion est
 * souvent déjà dans le DOM, simplement `display:none`. Sans ces attributs, le
 * badge n'apparaîtrait qu'au rechargement de la page.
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
    // Découverte d'abord : une racine ombrée apparue à cette mutation doit être
    // dans `allInputs()` pour le rafraîchissement qui suit.
    discoverShadowRoots();
    refreshBadge();
  }, 150);
}

/** Racines déjà observées (document + shadow roots découverts). */
const observedRoots = new WeakSet<Node>();

const OBSERVE_OPTIONS: MutationObserverInit = {
  childList: true,
  subtree: true,
  attributes: true,
  attributeFilter: [
    'type',
    'class',
    'style',
    'hidden',
    'disabled',
    'readonly',
    'autocomplete',
    'aria-hidden',
  ],
};

/** Observe une racine (document ou shadow root) une seule fois. */
function observeRoot(root: Node): void {
  if (observedRoots.has(root)) return;
  observedRoots.add(root);
  new MutationObserver(scheduleRefresh).observe(root, OBSERVE_OPTIONS);
}

function startObserving(): void {
  // documentElement (jamais remplacé) plutôt que body : couvre tout le
  // document et survit aux SPA qui réécrivent le <body>.
  observeRoot(document.documentElement);
}

async function init(): Promise<void> {
  await loadSettings();
  // Position du badge mémorisée (glisser-déposer), bornée au viewport.
  applyBadgePos();

  // Sous-frame : le badge n'apparaît que si la frame du haut n'a pas déjà un
  // formulaire (sinon deux badges se superposeraient sur la même page).
  if (!IS_TOP_FRAME) {
    const resp = await sendRequest<TopFrameHasFormResponse>({
      type: 'TOP_FRAME_HAS_FORM',
    });
    isPrimaryFrame = !resp?.hasForm;
  }

  // Découverte des racines ombrées avant le premier calcul : un composant
  // « upgradé » avant l'injection du script est dans le DOM, pas dans un
  // événement de mutation.
  discoverShadowRoots();
  startObserving();
  refreshBadge();
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', () => void init(), { once: true });
} else {
  void init();
}
