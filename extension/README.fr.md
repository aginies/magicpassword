# MagicPassword — Extension web (Chrome + Firefox, MV3)

[English](README.md) · **Français**

Extension de gestionnaire de mots de passe qui **lit les coffres MagicPassword**
(fichiers `.mpvault` produits par l'app Flutter) et permet de les **remplir
automatiquement** sur les pages web.

Le code est **multi-navigateurs** grâce au `webextension-polyfill` (API
`browser.*` basée sur les Promesses) : le même bundle JS fonctionne dans
Chrome et Firefox. Le manifeste source déclare à la fois `background.scripts`
(Firefox) et `background.service_worker` (Chrome), comme recommandé par MDN ;
le build écrit un **manifeste filtré par navigateur** dans un répertoire de
sortie par navigateur — `dist/firefox/` et `dist/chrome/` — les deux manifestes
étant incompatibles (le build Firefox retire la permission Chrome `offscreen`
et `service_worker`, qui font des warnings côté Firefox ; à l'inverse un build
Firefox chargé dans Chrome n'aurait aucun background, `background.scripts` y
étant ignoré).

## Architecture

```
┌─────────────┐   OPEN_VAULT (fichier + mdp)   ┌──────────────────────┐
│   Popup     │ ─────────────────────────────▶ │  Background (SW)     │
│ popup.html  │ ◀───────────────────────────── │  background.ts       │
│ popup.ts    │   GET_STATE / GET_ENTRIES      │  · ouvre l'enveloppe │
└─────────────┘                                │  · KDBX4 → entrées   │
                                               │  · chrome.storage.   │
┌─────────────┐   GET_ENTRIES                  │      session         │
│  Content    │ ─────────────────────────────▶ │  · auto-lock 5 min   │
│  content.ts │ ◀───────────────────────────── └──────────────────────┘
└─────────────┘   entrées (remplissage local)
```

- **Background** (service worker) : seul à ouvrir le coffre et à détenir les
  entrées déchiffrées. Elles vivent dans `chrome.storage.session` (mémoire,
  purgée à la fermeture du navigateur) avec un **auto-lock après 5 min**
  d'inactivité utilisateur (réglable de 1 min à 24 h), appliqué par une alarme
  `vault-lock` (survit aux arrêts du service worker ; l'activité passive d'une
  page ne le reporte jamais). Le mot de passe maître n'est **jamais persisté**. Le coffre déchiffré
  est aussi gardé **en mémoire** du service worker : `storage.session` reste la
  source de vérité (il survit à la suspension du worker), mais chaque lecture y
  coûtait une IPC et un clone de toutes les entrées — seules les transitions
  (ouverture, verrouillage, activité) y écrivent désormais.
  `GET_ENTRIES` venu d'un content script est **filtré sur l'URL de la frame
  émettrice** (`sender.url`) : une page ne reçoit passivement que ses propres
  entrées ; la liste complète exige une action explicite (`GET_ALL_ENTRIES` :
  « Afficher toutes les entrées » ou recherche dans le panneau). Le raccourci
  de remplissage diffuse une offre sans secret (`FILL_OFFER`) et n'envoie
  l'entrée qu'à la frame qui l'accepte, après revalidation de son URL.
- **Popup** : le popup de la barre d'outils ne peut PAS ouvrir de sélecteur de
  fichiers (le navigateur le referme dès que la boîte de dialogue native prend
  le focus → le fichier choisi est perdu). Il ne fait donc que : déverrouiller
  un coffre mémorisé (copie du fichier conservée, mot de passe redemandé),
  ouvrir la fenêtre ci-dessous, puis naviguer/rechercher les entrées et copier
  utilisateur/mot de passe. Les secrets copiés sont effacés du presse-papiers
  après 45 s (alarme + document offscreen sur Chrome, page de fond sur Firefox).
- **Fenêtre d'ouverture** (`popup.html?view=window`, même document, ouverte par
  `windows.create({type: 'popup'})`) : le formulaire fichier + mot de passe.
  Le choix du `.mpvault` s'y fait, là où rien ne se referme sous les doigts.
- **Content script** : détecte les formulaires de connexion, affiche un badge
  flottant (Shadow DOM, isolé du CSS de la page) et remplit le formulaire.

Firefox **≥ 142** requis (`browser_specific_settings.gecko.strict_min_version`).

### Chaîne crypto (identique à l'app Flutter — voir `core/`)

```
mot de passe → SHA-256² → Argon2d (TypeScript) → clé KDF
   ├─ vérification : clé publique KEM dérivée == clé stockée
   └─ KEM hybride (ML-KEM-768 + X25519) → session key
        └─ AES-256-GCM → KDBX4 interne → (parser) entrées
```

L'interop est vérifiée par `test/interop.test.ts` (un fichier `.mpvault`
généré en Dart est ouvert et parsé en JS).

## Remplissage sur les pages web

La logique pure est dans `src/autofill.ts` (sans DOM, testée sous Node), le
widget dans `src/content.ts`. Rien n'est rempli sans un clic — ou sans l'option
ci-dessous.

- **Badge** : affiché seulement si la page contient un `input[type="password"]`,
  un champ masqué en CSS (`-webkit-text-security: disc` sur un `type="text"` —
  les banques et les SPA font ça pour contourner le gestionnaire natif), ou un
  champ d'identifiant seul — première étape d'une connexion en deux temps
  (Google, Microsoft, Dealabs, HelloCSE…) : soit `autocomplete` contient
  `username`, soit le champ est nommé comme un identifiant (`login`,
  `identifiant`, `username`, `account`…) dans un formulaire qui a un bouton de
  validation et pas de mot de passe. En bas à droite, dans un **Shadow DOM
  fermé** (le CSS de la page ne peut ni le restyler ni le masquer). Revérifié à
  chaque mutation du DOM — ajouts d'éléments *et* changements de
  `class`/`style`/`hidden`/`disabled`, donc une modale de connexion ouverte
  depuis un bloc `display:none` reçoit le badge — au plus toutes les 150 ms. Un
  champ de newsletter (`type="email"`, `autocomplete="email"`) ou un
  formulaire de recherche (`name="q"`) ne déclenche rien.
- **Rien n'est écrit dans un champ que personne ne voit** : hors écran
  (`left:-9999px`), `display:none`, `visibility:hidden`, `opacity:0`, taille
  nulle, désactivé ou en lecture seule — ignorés. Ce n'est pas cosmétique : un
  champ mot de passe caché est le honeypot classique d'exfiltration, et remplir
  le **premier** `input[type=password]` de la page livrerait le mot de passe au
  site sans que l'utilisateur voie quoi que ce soit. Un champ déclaré comme
  **nouveau** mot de passe (`autocomplete="new-password"` : inscription,
  changement) n'est jamais rempli non plus — le mot de passe existant y
  échouerait.
- **Shadow DOM** : la détection traverse les **shadow roots ouverts**, donc un
  formulaire de connexion en web component (hors de portée de
  `document.querySelectorAll`) est trouvé, et chaque racine découverte reçoit son
  propre `MutationObserver`. La liste des racines connues est maintenue à part :
  un rafraîchissement interroge `document.querySelectorAll('input')` puis chaque
  racine nativement — pas de parcours manuel du DOM à chaque mutation, donc un
  thread de page rendu à l'utilisateur (un formulaire apparaissant dans un web
  component est vu en 150 ms, et un rendu dont le formulaire n'a pas changé
  s'arrête sans toucher au DOM).
- **Popup** : la liste est plafonnée à 50 lignes (au-delà, « affinez la
  recherche » — le filtrage, lui, porte sur tout le coffre) et la recherche est
  décalée de 150 ms : sur un coffre de plusieurs milliers d'entrées, on ne
  reconstruit plus toutes les lignes à chaque frappe.
- **Panneau** : d'abord les entrées dont l'URL correspond à la page
  (`matchesUrl()` : même hôte, plus le préfixe de chemin si l'entrée a un
  chemin ; une entrée `https` ne correspond jamais à une page `http` — pas de
  mot de passe en clair), le reste derrière un bouton *« Afficher toutes les
  entrées (n) »*. Sans correspondance, le panneau affiche *« Aucune entrée pour
  ce site »* — la liste ne cache jamais silencieusement le contenu du coffre.
- **Recherche** (`src/search.ts`) : le panneau s'ouvre avec un champ focalisé,
  donc on tape directement. Les termes portent sur le titre, l'identifiant,
  l'URL, les tags et le chemin de groupe — jamais le mot de passe — sans tenir
  compte de la casse **ni des accents** (`cafe` trouve *Café de la Gare*), et
  plusieurs termes séparés par des espaces doivent tous correspondre
  (`git ali` → *GitHub / alice*). La recherche porte sur **toutes** les entrées,
  y compris celles encore repliées derrière « Afficher toutes les entrées ».
  `↑`/`↓` surlignent, `Entrée` remplit la correspondance surlignée (ou la
  première), `Échap` referme. La liste du popup utilise le même filtre.
- **Remplissage** : setter natif + événements `input`/`change`, donc les champs
  contrôlés par React/Vue/Angular acceptent la valeur. Un champ déjà saisi n'est
  jamais écrasé.
- **Codes 2FA (TOTP)** : quand l'entrée porte une URI `otpauth://` (ou un secret
  Base32 nu), le code est calculé localement (`src/totp.ts`, RFC 6238 —
  SHA1/SHA256/SHA512, 6 à 8 chiffres, période 30 ou 60 s) et rempli dans le champ
  `autocomplete="one-time-code"` de la page au moment du remplissage — sans clic
  supplémentaire ni changement d'application. Sur les sites sans cet attribut, le
  panneau affiche le code et son compte à rebours au-dessus de la liste ; un clic
  sur la ligne le remplit. Le remplissage automatique est plus strict : il ne
  touche que le champ **explicite** `one-time-code`, jamais un champ deviné à
  partir de son nom (`code`, `otp`…) — un champ de code promo n'est pas un champ
  2FA. HOTP (à compteur) est refusé : il ne peut pas être rejoué.
- **Remplissage automatique au chargement** (case dans le popup →
  `autofillOnLoad` dans `storage.local`) : si l'entrée correspondante existe et
  que les deux champs sont vides, le formulaire est rempli une fois et le badge
  affiche *« Rempli »*. Une tentative par URL : une SPA qui passe de « / » à
  « /login » retente, mais la même page n'est jamais remplie deux fois.
- **Connexions en deux temps** (e-mail, puis mot de passe) : sur une étape qui
  n'a qu'un identifiant, seul celui-ci est rempli (badge *« Rempli »*) ; quand le
  champ mot de passe apparaît, une nouvelle tentative le remplit. Seuls les
  champs vides sont écrits, donc une saisie en cours n'est jamais écrasée — et
  si l'identifiant affiché diffère de celui de l'entrée, rien n'est fait :
  remplir le mot de passe d'un autre compte ne ferait qu'échouer la connexion.
- **Raccourci clavier** `Ctrl+Shift+L` / `Cmd+Shift+L`
  (`commands.fill-last-used`) : remplit avec la dernière entrée utilisée
  (`lastUsed` dans `storage.local`). Il ne se déclenche que si l'URL de l'onglet
  actif correspond à cette entrée — jamais les identifiants de la banque sur la
  page d'à côté — et la frame qui remplit revérifie l'entrée contre **sa propre**
  URL.
- **iframes** : `all_frames: true`. La correspondance se fait toujours avec l'URL
  de la frame qui remplit, jamais celle de la page hôte : une iframe posée sur
  `banque.fr` ne reçoit que les entrées de son propre site, donc une frame tierce
  (pub, commentaire, widget) ne peut pas capter le mot de passe de la page hôte.
  Une seule frame affiche le badge (« principale » : la seule à contenir un
  formulaire, sinon celle du haut) : une connexion dans une iframe fonctionne et
  n'est jamais remplie deux fois.
- **Coffre verrouillé** : le badge indique *« Déverrouillez le coffre »*, le
  remplissage automatique retente au plus toutes les 5 s — inutile de recharger
  après un déverrouillage depuis le popup.

## Écrire dans le coffre en ligne (push)

Avec un coffre **en ligne**, le popup peut écrire sur le serveur — le mode
fichier local reste en lecture seule (aucun chemin d'écriture réseau n'y
existe). Trois points d'entrée :

- **« ➕ Nouvelle entrée »** dans le popup (titre, identifiant, mot de passe,
  URL) ;
- **crayon** sur une entrée : édite l'identifiant et le mot de passe par UUID
  (titre et URL restent en lecture seule en v1 — le sérialiseur ne sait pas les
  changer) ;
- **bandeau « Enregistrer ce login ? »** quand un formulaire est soumis sur une
  page dont le coffre ne connaît pas l'identifiant : le login tapé est proposé
  une fois (TTL 10 min, mémoire seule — jamais sur disque), et seulement si
  aucune entrée du site ne porte déjà cet identifiant (modifier un login
  existant se fait au crayon, pour ne pas créer de doublons).

Chaque modification devient un **patch** KDBX4 (`add-login` /
`set-credentials`) appliqué au coffre de `storage.session`, puis poussé sous le
**verrou de push** du serveur : `lock → pull → push → unlock` (même protocole
que l'app Flutter, voir `plan/2026-12-08_extension-push.md`). Un `423` (un
autre appareil synchronise) n'écrase jamais : on réessaie plus tard. Le blob
est ré-sérialisé **sans perte** — historique, champs personnalisés, icônes et
pièces jointes des entrées non touchées survivent au round trip (tests
d'interop TS ↔ Dart dans les deux sens).

La barre supérieure porte aussi un bouton **🔄 Synchroniser** (mode en ligne,
coffre déverrouillé) : il tire le dernier blob serveur — lecture seule, sans
verrou — et affiche à côté la date + heure de la dernière synchro, comme dans
l'app. L'horodatage est le seul élément de sync persisté sur disque
(`storage.local`) ; le reste reste en mémoire.

## Développement

```bash
npm install
npm run build        # → dist/firefox/ (défaut ; manifeste sans les clés Chrome)
npm run build:chrome # → dist/chrome/  (manifeste complet)
npm run watch        # build en continu (Firefox ; watch:chrome pour Chrome)
npm run clean        # supprime dist/ et dist-artifacts/
npm run icons        # redimensionne l'icône de l'app (../icon.png) → icon-{16,32,48,128}.png
npm test             # tests url_match + totp + search + autofill + content DOM + i18n + interop
npm run typecheck    # tsc (src + tests)
```

`test/autofill.test.ts` couvre les décisions pures (`pickAutofill`,
`shouldAutofill`) et le câblage lu dans les sources ;
`test/content_dom.test.ts` exécute le **vrai bundle esbuild** de `content.ts`
dans un DOM (`linkedom`) avec des stubs de `browser.*` — badge, filtrage du
panneau, remplissage, protection de la saisie en cours, connexion en deux temps
(identifiant puis mot de passe), champs cachés/honeypot, formulaires
d'inscription, formulaires dans un shadow root, remplissage TOTP, `FILL_ENTRY`.
`linkedom` est une dépendance de développement, jamais livrée dans `dist/`.
`test/totp.test.ts` compare les codes aux vecteurs de la RFC 6238 (SHA1, SHA256,
SHA512) : un code faux ferait juste échouer la connexion.

### Traductions

La langue de l'interface suit le navigateur (`browser.i18n.getUILanguage()`),
pas le coffre : le français est la langue par défaut, l'anglais et l'allemand
sont des traductions complètes.

```
_locales/fr/messages.json   # default_locale (manifeste)
_locales/en/messages.json
_locales/de/messages.json
```

- `manifest.json` utilise les substitutions `__MSG_…__` pour `description` et
  `action.default_title` ;
- `popup.html` est du HTML statique : il porte des attributs `data-i18n` /
  `data-i18n-placeholder` appliqués au démarrage par `applyI18n()`
  (`src/i18n.ts`), le texte français servant de repli dans le markup ;
- `popup.ts` et `content.ts` appellent `t('clé', 'repli')` ;
- `test/i18n.test.ts` échoue si une clé manque dans une langue, est utilisée
  sans être définie, ou est vide.

### Icônes

L'icône de l'app `icon.png` (racine du repo) est la source unique ;
`npm run icons` (ImageMagick ou Pillow) la redimensionne en
`icons/icon-{16,32,48,128}.png`, référencés par `icons` et
`action.default_icon` du manifeste et copiés dans `dist/<navigateur>/icons/`.

### Épinglage de l'icône (`action.default_area` + page d'accueil)

Aucun navigateur ne permet à une extension de s'épingler elle-même :
`chrome.action` n'expose ni propriété ni méthode d'épinglage. Deux mécanismes
couvrent le besoin :

- **Firefox** — déclaratif : `action.default_area: "navbar"` dans le manifeste
  place l'icône dans la barre d'outils dès l'installation (le défaut,
  `"menupanel"`, la range dans le panneau des extensions). À savoir : Firefox
  mémorise `default_area` par identifiant d'add-on, il faut donc changer l'id
  pour qu'une installation *existante* adopte une nouvelle valeur ; en
  chargement temporaire (`about:debugging`) la valeur est relue à chaque fois.
- **Chrome / Edge / Brave / Opera** — `default_area` est ignoré (comme
  `browser_specific_settings` ; Chrome se contente d'un warning de manifeste).
  L'icône arrive dans le menu « pièce de puzzle » et l'utilisateur doit
  l'épingler. `welcome.html` (ouvert une fois par `runtime.onInstalled` quand
  `reason === "install"`) lui montre les deux clics ; sa branche Firefox se
  contente d'indiquer que l'icône y est déjà. Sur un parc géré, la politique
  d'entreprise `ExtensionSettings` → `toolbar_pin: "force_pinned"` l'impose.

`test/manifest_action.test.ts` verrouille les deux moitiés : `default_area`
présent, `welcome.html` bundlé (`welcome.js`) et copié dans la sortie de build,
ouvert à l'installation seulement, et toutes ses clés `data-i18n` traduites dans
toutes les langues.

### Manifeste par navigateur & lint

Le `manifest.json` source déclare les deux mondes, mais chaque navigateur
rejette en warning les clés de l'autre : Firefox refuse la permission Chrome
`offscreen` (effacement du presse-papiers sans focus) et ignore
`background.service_worker`. Le build filtre donc le manifeste et écrit **un
répertoire par navigateur** (deux manifestes distincts ne peuvent pas partager
un même dossier de sortie) :

- `node esbuild.config.mjs` (défaut, **Firefox** — le navigateur de dev du
  projet) : → `dist/firefox/`, avec `offscreen` et
  `background.service_worker` retirés ; charger ce dossier dans Firefox ne
  produit donc aucun warning. Firefox efface le presse-papiers depuis sa page
  de fond (pas besoin de l'API offscreen).
- `node esbuild.config.mjs --chrome` : → `dist/chrome/`, manifeste tel quel —
  Chrome ≥ 121 ignore silencieusement `background.scripts`.

Les deux répertoires cohabitent : rebâtir l'un ne touche pas l'autre, on peut
donc garder les deux extensions chargées en même temps (pratique pour un test
côte à côte). Ne pas charger le build *Firefox* dans Chrome : `background.scripts`
y est ignoré, l'extension tournerait sans aucun script de fond.

`npm run lint:firefox` construit d'abord la variante Firefox, puis lint :
**0 erreur, 0 warning**.

### Empaquetage pour les stores

```bash
npm run package:chrome   # → dist-artifacts/magicpassword-<ver>-chrome.zip
npm run package:firefox  # → dist-artifacts/magicpassword-<ver>-firefox.xpi (web-ext build)
npm run package:amo      # → dist-artifacts/magicpassword-<ver>-amo.zip (à téléverser sur addons.mozilla.org)
npm run package:source   # → dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
npm run package          # les trois
npm run lint:firefox     # web-ext lint dist (validation du manifeste AMO)
```

`package:amo` produit le même bundle Firefox que `package:firefox` — le `.xpi`
*est* un zip — mais sous le nom `.zip` attendu par le formulaire de dépôt
d'addons.mozilla.org ; AMO accepte l'un ou l'autre. Joindre au `.zip` l'archive
source ci-dessous (le bundle est minifié, un relecteur ne peut pas le lire).

Les packages sont générés en mode production (sans sourcemaps) et versionnés
depuis le `manifest.json`. `dist-artifacts/` est ignoré par git.

Depuis la racine du dépôt, `./build.sh chrome`, `./build.sh firefox` et
`./build.sh extension-source` enrobent ces trois scripts (et
`./build.sh extension` fait le build + les trois paquets).

#### Archive source (`package:source`)

Le paquet livré est minifié par esbuild : un store qui relit le code ne peut pas
le lire. `npm run package:source` produit l'archive à joindre à une publication —
addons.mozilla.org en particulier :

```
dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
└── magicpassword-<ver>/     manifest.json, package.json, package-lock.json,
                             esbuild.config.mjs, tsconfig*.json, *.html,
                             src/, scripts/, _locales/, icons/, test/,
                             README*.md, LICENSE, SOURCE.txt
```

`scripts/source-tarball.mjs` copie une **liste blanche** — jamais `node_modules/`,
`dist/`, `dist-artifacts/` ou `.git/` (revérifié après la copie, qui se fait dans
un dossier temporaire : l'arbre de travail n'est jamais modifié). `SOURCE.txt`
rappelle la recette de reconstruction (`npm ci && npm run build:chrome`) et la
version de Node. `icons/` sont des *entrées* du build, donc inclus.

## Charger l'extension (mode développeur)

1. `npm run build` (Firefox, défaut) ou `npm run build:chrome` (Chrome) —
   génère respectivement `dist/firefox/` ou `dist/chrome/`

**Chrome**
2. Ouvrir `chrome://extensions` → activer le **Mode développeur**.
3. **Charger l'extension non empaquetée** → sélectionner le dossier `dist/chrome/`.

**Firefox**
2. Ouvrir `about:debugging#/runtime/this-firefox`.
3. **Charger un module temporaire…** → sélectionner le `manifest.json` de `dist/firefox/`.
   (Le mode temporaire se désactive à la fermeture de Firefox ; pour une
   installation permanente, empaqueter en `.xpi` via `web-ext build`.)

4. Cliquer sur l'icône de l'extension → **« Ouvrir un coffre… »** ouvre une
   petite fenêtre où choisir le `.mpvault` et saisir le mot de passe (cocher
   « Mémoriser le fichier du coffre » pour ne plus avoir à le re-sélectionner
   ensuite — le mot de passe maître reste redemandé à chaque ouverture, il
   n'est jamais stocké).

## Sécurité

- Le mot de passe maître est utilisé une fois pour ouvrir l'enveloppe, puis
  jeté (non stocké, non loggué). « Mémoriser » ne conserve qu'une copie du
  **fichier chiffré** ; les mots de passe persistés par les versions ≤ 0.6
  sont effacés à la mise à jour.
- Les entrées déchiffrées sont en `chrome.storage.session` (mémoire seule) et
  verrouillées après 5 min d'inactivité utilisateur (alarme) ou via le bouton
  « Verrouiller ». L'activité passive d'une page (mutations DOM) ne prolonge
  jamais le déverrouillage.
- Exposition minimale : un content script ne reçoit que les entrées
  correspondant à l'URL de sa propre frame ; le coffre complet ne transite que
  sur action explicite, et le raccourci de remplissage n'envoie le mot de passe
  qu'à une seule frame validée — jamais diffusé aux iframes tierces.
- Remplir une entrée d'un **autre site** (liste « Afficher toutes les
  entrées ») exige une seconde confirmation explicite dans le panneau
  (« Remplir quand même ») : un clic unique — éventuellement détourné par une
  page qui superpose ses propres éléments (UI redressing) — ne peut jamais
  envoyer les identifiants d'un site sur une autre origine.
- **Limite connue — recherche du panneau in-page** : les résultats sont
  rendus dans un shadow root fermé que la page ne peut pas lire, mais
  `keydown` est un événement *composed* : un listener de la page en phase de
  *capture* au niveau du document peut observer la requête tapée dans la
  recherche du panneau. Sur une page non fiable, préférer le popup / la
  fenêtre dédiée pour une recherche dans tout le coffre.
- Les mots de passe / codes TOTP copiés sont effacés du presse-papiers après
  45 s.
- Coffre en ligne (sync lecture/écriture — les push sont des blobs chiffrés
  comme les pull, le serveur ne voit jamais de clair) : **HTTPS obligatoire** (http toléré
  sur localhost), checksum du blob vérifié avant déchiffrement. Le mot de
  passe serveur n'est jamais stocké. Le **jeton de session** ne vit que dans
  `chrome.storage.session` : il n'est jamais écrit sur disque
  (`storage.local`), disparaît à la fermeture du navigateur et le mot de
  passe serveur est donc redemandé une fois par session de navigateur. Les
  versions précédentes le persistaient dans `storage.local` (« rester
  connecté ») : un Bearer de 24 h en clair sur disque, lisible par toute
  sauvegarde du profil ou un accès lecture au répertoire du navigateur,
  pour gagner quelques secondes de saisie. À la déconnexion, la session est
  révoquée côté serveur (`DELETE /api/session`). Le mot de passe maître reste
  la seule porte du contenu. Messages sensibles
  (ouverture/verrouillage/réglages/sync) acceptés depuis les seules pages de
  l'extension.
- Le remplissage s'effectue localement dans la page ; les entrées transitent
  uniquement entre l'extension et elle-même (`chrome.runtime`), jamais sur le
  réseau.
- Aucun champ invisible (`display:none`, `opacity:0`, hors écran, taille nulle)
  n'est rempli : c'est le motif honeypot utilisé pour exfiltrer des identifiants
  via le remplissage automatique des gestionnaires de mots de passe.
- Les secrets TOTP ne quittent jamais la machine et ne partent sur aucun
  serveur : le code est calculé depuis l'entrée en `chrome.storage.session`,
  dans le content script.
- **Groupes de partage** : l'extension ne les ouvre pas. La clé d'un groupe
  arrive par QR/code dans l'app Flutter ; l'extension ne travaille que sur le
  coffre personnel (fichier local ou compte en ligne).

## Notes de build

Le KDF du coffre (Argon2d) est en **TypeScript pur** : `@noble/hashes`, la
bibliothèque déjà utilisée pour SHA-2, HMAC et HKDF — pas de WebAssembly, pas de
module natif, aucune dépendance de plus. `test/interop.test.ts` ouvre un coffre
produit par le cœur Dart (`core/tool/gen_test_vault.dart`) : c'est ce test qui
verrouille la compatibilité octet pour octet avec `pointycastle`, à chaque run.

Historique : c'était `argon2-browser` (WASM, dernière version en 2020). Le faire
tourner sous MV3 coûtait trois rustines — un binaire embarqué en base64
(`src/argon2-wasm-b64.ts`, 33,7 Ko régénérés à chaque build), un plugin esbuild
pour neutraliser sa branche Node (`require('fs')`, `require('path')`,
`require('*.wasm')`) et `'wasm-unsafe-eval'` dans la CSP. Les trois ont disparu.
Le prix, mesuré sur les paramètres réels du coffre (128 Mio, t = 2, p = 1,
sortie 32 o) : **860 ms en JS contre 405 ms en WASM (×2,1)** — une fois par
déverrouillage, pour un KDF volontairement lent de toute façon.

### CSP : aucun eval du tout

```json
"content_security_policy": {
  "extension_pages": "script-src 'self'; object-src 'self'"
}
```

- plus rien ne compile de WebAssembly, donc `'wasm-unsafe-eval'` est inutile ;
- `'unsafe-eval'` est refusé en MV3 et ferait rejeter l'extension ;
- `object-src` est exigé par Chrome ; la même politique couvre le popup et le
  service worker.

`test/manifest_csp.test.ts` verrouille tout ça : tout élargissement
(`'unsafe-eval'`, `'unsafe-inline'`, `'wasm-unsafe-eval'`) fait échouer le test.
