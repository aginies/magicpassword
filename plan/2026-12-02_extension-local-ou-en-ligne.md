# Extension — source du coffre : local ou en ligne (lecture seule)

> Suite directe de `plan/2026-12-02_extension-improvements.md` §1 (« le grand
> écart : pas de synchro ») et §6 (« édition d'entrées bloquée tant que la
> synchro n'existe pas »).
>
> **But** : laisser l'utilisateur choisir la **source** du coffre — **fichier
> local** ou **serveur en ligne** — par un réglage simple à basculer. Les deux
> modes sont en **lecture seule** (l'extension n'écrit jamais au coffre = la
> voie « sûre »). L'écriture/édition reste un ticket séparé (phase 2).
>
> Rien n'est implémenté ici : c'est le plan du changement.

## 1. État actuel (on s'appuie dessus)

- L'extension est déjà **en lecture seule** : elle lit un `.mpvault` local, le
  déchiffre, met le coffre en cache dans `storage.session` (effacé à la
  fermeture du navigateur), et ne fait que l'auto-remplissage. **Aucune**
  création/édition/suppression d'entrée, aucun push.
- Le protocole serveur est déjà là (utilisé par l'app,
  `app/lib/sync/sync_client.dart`) :
  - `POST /api/login {email,password}` → `{token}`
  - `GET /api/vault` (Bearer) → `{blob, version, timestamp, checksum}` — le
    blob est l'enveloppe MPQ1 **chiffrée E2E** (le serveur ne voit jamais le
    clair).
  - (`PUT /api/vault` = push — **non utilisé** en lecture seule.)
- L'extension a déjà toute la crypto (`openEnvelope`, argon2 WASM, AES-GCM,
  KEM) et le parseur kdbx — elle sait déjà déchiffrer un blob.
- Le manifest a déjà `host_permissions: http(s)://*/*` (pour le content
  script) → **aucun changement de manifest** pour parler au serveur.
- La crypto + le cache du coffre vivent dans le **service worker**
  (`background.ts`) ; le document offscreen ne sert qu'au presse-papiers.

## 2. Design

### 2.1 Le réglage : source du coffre
- Nouveau réglage `vaultSource: 'local' | 'online'` (préférence non sensible).
- Défaut : `local` (comportement actuel, aucune surprise).
- Bascule à tout moment depuis le popup (état verrouillé) — un contrôle clair
  à deux options.
- Stockage : `storage.local` (persistant) — **confirmé** (option A, §7).

### 2.2 Mode local (inchangé, rendu explicite « lecture seule »)
- Flux actuel : choisir le `.mpvault` → mot de passe maître → déchiffrer →
  cache `storage.session`.
- Aucune écriture (déjà le cas).

### 2.3 Mode en ligne (nouveau, lecture seule)
- **Connexion** : URL du serveur + email + mot de passe serveur → jeton.
  - On retient l'URL + l'email (pas le mot de passe serveur).
  - **Jeton : `storage.session` UNIQUEMENT, jamais `storage.local`** (décision).
    Effacé à la fermeture du navigateur → re-connexion à chaque session.
    Pas d'option « me garder connecté ».
- **Pull** : `GET /api/vault` → blob → déchiffrer avec le mot de passe maître
  (saisi, jamais persisté) → cache `storage.session`.
  - **Le dernier blob est mis en cache dans `storage.session`** (décision) :
    pas de re-pull à chaque déverrouillage dans la session, et si le serveur
    tombe en cours de session, les données restent utilisables. (Effacé à la
    fermeture → pas d'hors-ligne entre les sessions ; voir §3.)
- **Lecture seule** : pas de push. L'extension ne modifie jamais le coffre.
- **Fraîcheur** : pull au déverrouillage (si pas encore pullé dans la
  session) ; bouton « Actualiser » pour forcer un re-pull.
- **Hors ligne** : si le serveur est injoignable ET qu'il n'y a pas de blob
  en cache, erreur claire (on ne charge pas). Pas de repli silencieux sur une
  copie locale périmée.

### 2.4 Garantie lecture seule (la voie « sûre »)
- L'extension n'écrit jamais au coffre, quel que soit le mode. (Elle ne le
  peut déjà pas ; on le garde et on l'écrit dans la doc.)
- Conséquences : aucun conflit de synchro, aucun risque que l'extension
  corrompe le coffre. Les éditions se font dans l'app.

### 2.5 Auto-lock configurable (1–5 min)
- Aujourd'hui : verrouillage par inactivité **codé en dur à 5 min**
  (`LOCK_MS` dans `background.ts`, alarme `chrome.alarms` `vault-lock` +
  contrôle `lastActivity` à la lecture du coffre).
- Nouveau : réglage `autoLockMinutes: 1 | 2 | 3 | 4 | 5` (défaut **5**, =
  comportement actuel), choisi **dans la configuration**.
- L'alarme (`scheduleVaultLock`) et le contrôle `lastActivity` utilisent la
  valeur du réglage.
- (Le minimum de `chrome.alarms` est ~1 min → 1 min est le plus court possible.)

## 3. Sécurité
- **E2E** : le serveur ne stocke que le blob chiffré ; l'extension (comme
  l'app) détient le mot de passe maître pour déchiffrer.
- **`storage.local` : jamais de sensible** (décision). Ni jeton, ni mot de
  passe serveur, ni mot de passe maître, ni copie du fichier. Le jeton, le
  dernier blob et le coffre déchiffré vivent en `storage.session` (en mémoire,
  effacé à la fermeture du navigateur).
  - Conséquence : **l'hors-ligne ne marche que dans la session**. À chaque
    session : re-connexion + re-pull (en ligne) ou re-choix du fichier (local).
- **« Mémoriser » supprimé** (décision) : l'option existante qui gardait une
  copie du fichier en `storage.local` est **retirée**. En mode local, on
  re-choisit le fichier à chaque session.
- **Préférences non sensibles** (source, auto-lock, autofill, dernière entrée,
  position du badge) : en `storage.local` (persistent) — **confirmé** (option
  A, §7). Seules les données du coffre sont en `storage.session`.
- **Permissions hôte** : déjà larges (pour le content script). Durcissement
  optionnel : `optional_host_permissions` restreint au serveur de
  l'utilisateur (étape séparée).

## 4. UI
- **Configuration (écran de bienvenue / premier lancement)** (décision : le
  choix se fait **lors de la configuration**) :
  - choisir « Fichier local » ou « Serveur en ligne » ;
  - **auto-lock : 1 / 2 / 3 / 4 / 5 min** (défaut 5).
  - Local : flux sélecteur de fichier actuel.
  - En ligne : URL + email + mot de passe (connexion) → mot de passe maître
    (déchiffrement).
- **Popup (verrouillé)** : afficher le mode courant ; un contrôle pour
  basculer local↔en ligne ; le flux de déverrouillage correspondant au mode
  choisi.
- **Popup (déverrouillé)** : l'indicateur de source **réutilise le point vert
  rond existant** (`.vault-name .dot`, en haut à gauche, juste sous le titre)
  — pas de nouvel icône. Le point (couleur/libellé) indique « en ligne » vs
  « local » ; + heure du dernier pull + bouton « Actualiser » (mode en ligne).
- **i18n** : fr/en/de pour toutes les nouvelles chaînes.

## 5. Hors périmètre (phase 2, noté)
- **En ligne en lecture/écriture** (créer/éditer des entrées dans l'extension
  + push) : exige une UI d'édition, la ré-encryption du coffre, le push + la
  gestion de conflits (« le plus récent gagne »). Beaucoup plus gros ;
  l'extension est en lecture seule par conception aujourd'hui.
- Restreindre les permissions hôte à `optional_host_permissions`.

## 6. Croquis d'implémentation (fichiers)
- `extension/src/sync/sync_client.ts` — nouveau : client REST fin (login,
  pull), portage TS du `SyncClient` de l'app.
- `extension/src/sync/types.ts` — `VaultMeta`, exceptions.
- `extension/src/background.ts` — messages `SYNC_LOGIN`, `SYNC_PULL`,
  `SET_VAULT_SOURCE` ; jeton dans `storage.session` ; au déverrouillage en
  ligne, pull + déchiffrement ; **auto-lock lisible** (`autoLockMinutes`) dans
  l'alarme + le contrôle `lastActivity` ; **suppression de `REMEMBERED_KEY` /
  `sanitizeRemembered()`** (option « Mémoriser » retirée).
- `extension/src/messages.ts` — nouveaux types de messages.
- `extension/popup.html` + `extension/src/popup.ts` — bascule de mode +
  formulaire de connexion en ligne + indicateur/actualiser.
- `extension/welcome.html` + `extension/src/welcome.ts` — choix du mode au
  premier lancement.
- `extension/_locales/{fr,en,de}/messages.json` — nouvelles chaînes.
- Tests : `extension/test/sync_client.test.ts` (login/pull vs serveur mock),
  `extension/test/popup_dom.test.ts` (bascule de mode, flux en ligne).

## 7. Décisions (tranchées le 2026-12-02)
1. **Jeton** : `storage.session` UNIQUEMENT, **jamais `storage.local`**. Pas
   d'option « me garder connecté » → re-connexion à chaque session navigateur.
2. **Hors ligne** : **dernier blob en cache** (dans `storage.session`, par
   cohérence avec « jamais de `storage.local` ») → hors-ligne dans la session
   uniquement.
3. **Choix du mode** : **lors de la configuration** (écran de bienvenue), +
   bascule dans le popup.
4. **Indicateur en ligne** : **réutiliser le point vert rond existant**
   (`.vault-name .dot`, en haut à gauche du popup) — pas de nouvel icône.
5. **Auto-lock** : configurable **1–5 min** dans la configuration (défaut 5,
   = comportement actuel).
6. **« Mémoriser » supprimé** : plus de copie du fichier en `storage.local` ;
   le coffre (jeton, blob, mot de passe) est **par session uniquement**.
7. **Préférences non sensibles** (source, auto-lock, autofill, dernière entrée
   par site, position du badge) : restent en `storage.local` (persistent) —
   **option A**. Seules les données du coffre sont en `storage.session`.

→ **Plan figé** : plus de point ouvert.

## 8. Effort
- En ligne en lecture seule + réglage de source + UI + i18n + tests : ~1
  session concentrée (la crypto et le protocole sont déjà en place ; c'est
  surtout du câblage + UI).
- Phase 2 (lecture/écriture) : effort séparé, plus gros.
