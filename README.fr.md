# MagicPassword

[English](README.md) · **Français**

Gestionnaire de mots de passe multi-plateformes, **chiffré en post-quantique au
repos**, offline-first, dont le format interne est un **KDBX4 standard** (lisible
par KeePassXC, KeeWeb, pykeepass…).

Le cœur est un package **Dart pur, zéro C / zéro FFI** : même surface d'attaque
réduite, et un seul code pour Android, macOS, Linux et Windows (plus un CLI
Dart pur, `mpvault`).

## État du projet

| Phase | Contenu | État |
|---|---|---|
| 1 | Cœur du coffre : enveloppe PQC, KDBX4, générateur | ✅ fait |
| 2 (cœur) | Modèle typé, recherche, doublons, mètre de force | ✅ fait |
| 2 (app) | App Flutter, déverrouillage, auto-verrouillage, thème | ✅ fait |
| 3 | TOTP, partage QR | ✅ fait |
| 4 | Synchronisation E2E, **groupes de partage** | ✅ fait |
| 5 | Autofill, CLI, extension navigateur | ✅ fait (extension ✅, autofill ✅, CLI ✅) |

## Fonctionnalités

**App** (`app/`) — Flutter, sur Android, iOS, macOS, Linux et Windows :

- **Déverrouillage** : mot de passe maître, plus la biométrie en option —
  `local_auth` sur Android/iOS/macOS/Windows, **fprintd via D-Bus** sous Linux.
  La voie biométrique conserve le mot de passe
  maître dans `flutter_secure_storage` (keystore de la plateforme / Secret
  Service) ; elle est optionnelle et révocable dans les réglages.
- **Liste** : recherche multi-mots insensible à la casse, onglets *Tout /
  Favoris / Faibles / Réutilisés* (le coffre s'ouvre sur *Favoris*), **filtre
  par type** (web, carte, identité, compte bancaire, serveur, base de données,
  clé API, autre) et filtre par tag. L'onglet **Réutilisés** regroupe les
  entrées au même mot de passe, pour corriger un groupe d'un coup.
- **Détail / édition** : formulaires par type, générateur de mots de passe +
  mètre de force en direct, **TOTP** avec décompte, URL cliquables
  (http/https uniquement), champs personnalisés.
- **Partage QR** (sans serveur) : scan caméra (`mobile_scanner`) ou repli
  « coller » en base64 sans caméra.
- **Sync** : le blob chiffré est poussé **juste après chaque sauvegarde**,
  et tiré par la minuterie d'auto-sync (1/2/5/10 min, active par défaut), au
  déverrouillage et au retour au premier plan — la minuterie ne fait que des
  pulls. Un push échoué (hors ligne, session expirée) est rejoué au tick
  suivant : aucune modification n'attend la prochaine édition.
- **Groupes de partage** (onglet *Groupes*, serveur de sync requis) : un groupe
  est un coffre KDBX partagé, stocké chiffré sur le serveur. Sa clé (32 o) n'y
  transite jamais **en clair** : elle arrive par QR ou par le code de partage
  `MPG1…` (base32, 69 caractères, CRC — une faute de recopie est rejetée au lieu
  de produire une mauvaise clé). Un appareil qui la possède en dépose une copie
  **scellée** (chiffrée avec la clé de votre coffre personnel) : vos **autres
  appareils retrouvent la clé sans rescanner le QR**, le serveur n'y lit toujours
  rien. Création, ajout de membres, révocation (la clé **tourne** : les autres
  membres ont besoin de la nouvelle — leurs propres appareils la rescellent, les
  autres re-scannent le QR), partage d'une entrée vers un groupe (une copie :
  l'entrée personnelle n'est pas touchée), retrait d'un partage par glissement,
  recherche dans les entrées du groupe, sortie du groupe. Une entrée de groupe
  s'ouvre dans la **même vue détail** que le coffre personnel, avec les actions
  du groupe.
- **Réglages** : biométrie, auto-verrouillage (inactivité réelle — pointeur,
  touches et frappe) de 1 min à 1 h, ou jamais, thème (système / clair /
  sombre / **sombre AMOLED**), langue (FR/EN/DE), compte de sync (connexion,
  mot de passe serveur, suppression du compte), mot de passe maître,
  import/export CSV, corbeille, détails PQC.
- **i18n** : français, anglais, allemand.

**Extension navigateur** (`extension/`) — Chrome et Firefox, MV3, un seul
bundle :

- **Autofill** des champs mot de passe, masqués en CSS et des connexions en
  deux étapes ; badge flottant dans un Shadow DOM fermé, panneau avec
  recherche, correspondance d'URL par site (une entrée `https` ne remplit
  jamais une page `http`).
- **TOTP** calculé localement et rempli dans `autocomplete="one-time-code"`.
- **Jeton de session** en `chrome.storage.session` uniquement : jamais écrit
  sur disque, jamais le mot de passe serveur (TTL 24 h côté serveur, révoqué
  à la déconnexion).
- Les copies de coffre sont mémorisées ; les entrées déchiffrées vivent dans
  `chrome.storage.session` avec un verrou après 5 min d'inactivité.
- Pas de groupes de partage : leur clé arrive par QR/code dans l'app Flutter, et
  l'extension ne travaille que sur le coffre personnel (fichier local ou compte
  en ligne).

Les deux stores proposent le même paquet, déjà approuvé :

| Store | Lien |
|---|---|
| Chrome Web Store | <https://chromewebstore.google.com/detail/magicpassword/gmnmbmjhfajehgpihnmbfggcclanhkno> |
| Firefox Add-ons (AMSO) | <https://addons.mozilla.org/en-US/firefox/addon/magicpassword/> |

**Interface en ligne de commande** (`cli/`) — `mpvault`, Dart pur, sans
Flutter, livrée en binaire autonome (aucun SDK Dart requis pour l'exécuter) :

- **Shell interactif** : `mpvault` déverrouille le coffre **une seule fois**
  (mot de passe maître masqué, lu sur l'entrée standard — jamais en argument),
  puis exécute `list` / `get` / `apikey` / `code` / `show` jusqu'à `quit`. Le
  coffre est reverrouillé à la sortie.
- **Édition en mode brut** : TAB complète les commandes, les options **et les
  titres d'entrée** (possible uniquement ici — le coffre est déjà déverrouillé),
  Haut/Bas parcourent l'historique de la session, et Ctrl-A/E/U/W/D ainsi que
  les touches curseur habituelles fonctionnent.
- **Sélection par numéro** : `list` numérote chaque entrée ; `get 3` / `code 2`
  désignent la dernière liste affichée, bien plus rapide qu'un titre long.
- **Sortie typée** : les mots de passe (`get`) et clés API (`apikey`) partent
  bruts sur la sortie standard, donc exploitables par un canal ; les codes TOTP,
  les détails et les erreurs sont stylés sur un tty et simples sur un canal
  (`NO_COLOR` respecté, les mots de passe ne sont jamais stylés).
- **Emplacement du coffre** : `--vault <chemin>`, puis `MAGICPASSWORD_VAULT`
  (la même variable que l'app honor), puis l'emplacement par défaut de la
  plateforme.
- `mpvault completion bash|zsh|fish` affiche un script de complétion pour le
  shell *externe* ; `mpvault about` affiche la notice GPL.

Référence complète : [cli/README.fr.md](cli/README.fr.md).

## Arborescence

```
magicpassword/
├── core/                  # package Dart pur « magicpassword_core »
│   ├── lib/pqc/           #   primitives : KEM hybride, X25519, HKDF, AES-GCM
│   ├── lib/vault/         #   enveloppe, coffre, modèle typé, générateur, force,
│   │                      #   clé de groupe (`group_key.dart`) et son sceau
│   │                      #   pour vos autres appareils (`group_key_seal.dart`),
│   │                      #   TOTP, QR
│   ├── lib/import/        #   CSV navigateurs : parsing, plan de fusion, export
│   └── test/              #   tests unitaires (dart test)
├── core/kdbx/             # fork GPL-3.0 de kdbx.dart (voir plus bas)
├── app/                   # application Flutter (mobile + desktop)
│   ├── lib/ui/            #   écrans : liste, détail, édition, réglages, partage, groupes
│   ├── lib/state/         #   VaultController + GroupController (état de l'app)
│   ├── lib/sync/          #   clients de sync (coffre, groupes) + push/pull
│   └── test/              #   tests widget / unitaires (flutter test)
├── server/                # serveur de sync REST + SQLite (E2E)
├── extension/             # extension navigateur (Chrome + Firefox, MV3)
├── cli/                   # mpvault : CLI Dart pur — shell interactif, complétion
│                          #   TAB (terminal_editor.dart), list/get/code
└── scripts/               # version.sh (show/check/bump), check-i18n.sh
```

## Le coffre : comment ça marche

Un fichier `.mpvault` est un **fichier KDBX4 entier, encapsulé** dans une couche
post-quantique. Un seul KDF est exécuté à l'ouverture.

```
mot de passe maître
  └─ clé composite KDBX4 : SHA-256(SHA-256(pw))          ← identique à KeePass
       └─ Argon2d(salt, m, t, p)  [une seule fois]  ──► clé KDF (32 o)
            ├─ HKDF-SHA256(info "mpq1-kem-seed", 64 o) ─► seed ML-KEM-768
            ├─ HKDF-SHA256(info "mpq1-x25519",   32 o) ─► clé secrète X25519
            │       └─► paire KEM hybride (pk 1216 o, sk 2432 o)
            └─ clé du KDBX4 interne (mise en cache, pas de 2ᵉ KDF)

ouverture   : pk dérivée == pk stockée (comparaison en temps constant)
              sinon WrongPasswordException
              → décapsulation KEM hybride → clé de session 32 o
              → AES-256-GCM(session, nonce, KDBX4, AAD = en-tête de l'enveloppe)
              → le KDBX4 interne s'ouvre avec la clé KDF en cache
sauvegarde  : zéro KDF — encapsulation KEM éphémère fraîche, nonce GCM frais,
              MasterSeed du KDBX4 tourné
verrouillage: UnlockedVault.lock() / dispose() met la clé KDF à zéro
```

Points de conception qui comptent :

- **Interopérabilité réelle.** Le KDBX4 interne partage le sel et les paramètres
  KDF de l'enveloppe, et sa clé est la clé composite KDBX4 usuelle : il s'ouvre
  avec le seul mot de passe maître dans n'importe quel lecteur KDBX4. C'est
  vérifié par un test qui rejoue toute la dérivation avec les primitives
  publiques puis ouvre le fichier via le chemin standard
  (`core/test/interop_test.dart`).
- **L'en-tête est authentifié.** Tout le préfixe de l'enveloppe (paramètres KDF,
  sel, clé publique KEM, capsule, nonce) est lié au tag AES-GCM en tant qu'AAD :
  le remplacer ou le rejouer fait échouer le déchiffrement, et les paramètres KDF
  sont de plus bornés à la lecture (mémoire, itérations, parallélisme, version).
- **Détection de tamponnement.** ML-KEM en rejet implicite (Fujisaki-Okamoto) +
  tag GCM : un fichier altéré donne `WrongPasswordException`, jamais un contenu
  partiel.
- **X25519 face à un point de torsion** : renvoie 32 octets à zéro (RFC 7748)
  au lieu de lever une exception.

### Format binaire de l'enveloppe (v1)

```
offset  taille      champ
0       4           magic "MPQ1"
4       1           version (1)
5       1           réservé (0)
6       4           kdfMemoryKiB   (u32 BE)   [8 MiB .. 1 GiB]
10      2           kdfIterations  (u16 BE)   [1 .. 100]
12      1           kdfParallelism (u8)       [1 .. 64]
13      1           kdfVersion     (u8)       0x10 ou 0x13
14      32          outerSalt
46      2           kemPkLen (u16 BE) = 1216
48      kemPkLen    kemPublicKey  (ek ML-KEM-768 || xpk X25519)
…       2           kemCtLen (u16 BE) = 1120
…       kemCtLen    kemCiphertext (epk X25519 || ct ML-KEM-768)
…       2           nonceLen (u16 BE) = 12
…       nonceLen    nonce
…       reste       ciphertext = AES-256-GCM(KDBX4 interne), tag 16 o en fin

AAD = octets [0, début du ciphertext[  — tout ce qui précède
```

Une longueur inattendue, un paramètre KDF hors bornes ou un ciphertext plus court
que le tag lèvent `CorruptVaultException` ; un magic ou une version inconnus
lèvent `UnsupportedVaultException`.

### Primitives

| Rôle | Implémentation | Note |
|---|---|---|
| ML-KEM-768 | `pqcrypto` | Dart pur, FIPS 203 |
| X25519 | `core/lib/pqc/x25519.dart` | maison, RFC 7748, vecteurs de la RFC testés |
| HKDF-SHA256 | `core/lib/pqc/hkdf.dart` | maison, RFC 5869, vecteurs testés |
| AES-256-GCM | `pointycastle` | wrapper `core/lib/pqc/aes_gcm.dart` |
| Argon2d | `pointycastle` | variante imposée par le format KDBX4 |
| Argon2id | `pointycastle` (serveur) | hash du mot de passe **de compte**, RFC 9106 — hors coffre |
| KDBX4 | fork de `kdbx.dart` | voir ci-dessous |
| Mètre de force | `zxcvbn` | voir « Limites connues » |

**Pourquoi Argon2d et pas Argon2id ?** Le format KDBX4/KeePass ne définit que
l'Argon2d. Utiliser Argon2id ici rendrait le KDBX4 interne illisible ailleurs, ou
imposerait un second KDF (double coût au déverrouillage). Le choix est commenté
dans `VaultFile._deriveKdf`.

Cette contrainte ne concerne **que le coffre**. Côté serveur de sync, le mot de
passe **de compte** — distinct du mot de passe maître, qui ne quitte jamais
l'appareil — est haché en **Argon2id** (64 MiB, 3 itérations, 1 lane, RFC 9106)
dans `server/lib/src/auth.dart` ; les comptes créés en Argon2d avant la 0.9.4
restent valables et sont réhachés en Argon2id à leur première connexion
réussie. Voir [server/README.fr.md](server/README.fr.md#mots-de-passe-de-compte).

**Le KDF des coffres de groupe est volontairement léger.** Le mot de passe d'un
coffre de groupe n'est pas une phrase secrète mais `hex(K_g)`, une clé aléatoire
de 256 bits : Argon2 n'a aucune phrase à ralentir (la force brute est déjà à
2^256). Ces coffres sont donc créés avec 8 Mio × 1 itération
(`GroupController.groupVaultConfig`), soit ≈30 ms par ouverture au lieu d'≈1 s,
sans rien affaiblir. Le coffre personnel garde 128 Mio × 2. Les paramètres sont
relus dans l'en-tête du blob : les groupes créés avant ce changement (paramètres
pleins) s'ouvrent toujours.

## Modèle typé (Phase 2)

`Entry` et `Group` sont des wrappers fins au-dessus de l'API KDBX ; ils exposent
les champs standard (titre, URL, utilisateur, mot de passe, **clé API**, notes,
tags, OTP),
les blocs **carte bancaire** et **identité**, les champs personnalisés et le flag
favori. Les setters sont idempotents : reposer la même valeur ne marque pas
l'objet comme modifié.

```dart
final vault = await VaultFile.open(bytes, motDePasse);
final dev = vault.rootGroup.createGroup('Dev');
final entry = dev.createEntry()
  ..title = 'GitHub'
  ..username = 'moi'
  ..password = 's3cr3t!'
  ..isFavorite = true;

vault.search('github dev');        // multi-mots, insensible à la casse
vault.duplicatePasswords();        // groupes de mots de passe réutilisés
vault.recycleBin;                  // corbeille KDBX4
await vault.save();                // zéro KDF
vault.lock();                      // efface la clé KDF en mémoire
```

À savoir :

- **Suppression = corbeille.** `removeEntry`/`removeGroup` déplacent l'objet dans
  la corbeille KDBX4 (comme KeePass/KeePassXC) : c'est réversible, et l'objet
  survit à un save + reopen. La suppression **définitive** est un opt-in explicite
  (`removeEntryPermanently`/`removeGroupPermanently`) : elle est irréversible et
  écrit un enregistrement de suppression que la synchronisation rejouera sur tous
  les appareils.
- **La corbeille est exclue** de `entries`, `groups` et `search()` ; elle reste
  lisible via `recycleBin`.
- **Une suppression doit venir du bon groupe** : `groupeA.removeEntry(entréeDeB)`
  lève `ArgumentError` au lieu de supprimer n'importe où dans le coffre.
- **Wrappers** : chaque accès à `entries`/`subgroups`/`allGroups`/`allEntries`
  alloue de nouveaux wrappers. `==` compare l'objet KDBX sous-jacent (par uuid),
  l'identité Dart (`identical`) n'est donc pas stable — ne pas utiliser ces
  wrappers comme clé de `Map` en comptant sur l'identité.
- **Type d'entrée** : `entryType` stocke la catégorie choisie dans le formulaire
  (`web`, `card`, `identity`, `bankAccount`, `server`, `database`, `apiKey`,
  `other`). `resolvedType` la renvoie si elle est connue, sinon la déduit des
  champs remplis (carte, identité, web, clé API) et retombe sur `other` — c'est
  ce qu'utilisent le filtre par type et les icônes de la liste.
- **Échappatoires** : `Entry.kdbxEntry` et `Group.kdbxGroup` donnent l'objet brut
  du package kdbx ; c'est le seul accès prévu à l'API basse.

`PasswordGenerator` génère des mots de passe (longueur, familles de caractères,
caractères ambigus exclus, au moins un caractère par famille activée), et
`StrengthMeter` évalue la robustesse via zxcvbn (`StrengthResult` : score 0-4,
niveau, guesses, temps d'attaque, suggestions).

## Import / export CSV des navigateurs

L'app lit les CSV de mots de passe exportés par les navigateurs
(Chrome/Edge/Brave, Firefox, Safari — ainsi que les exports Bitwarden et
KeePass) pour les écrire dans le coffre ; elle sait exporter le coffre au
format CSV de Chrome, réimportable par tous les navigateurs ci-dessus.

- Le parsing (RFC 4180, détection du format par l'en-tête), le dédoublonnage
  interne au fichier et le plan de fusion avec le coffre (chaque ligne classée
  en *ajout* / *doublon* / *conflit*) sont en **Dart pur** dans
  `core/lib/import/` (`parsePasswordCsv`, `planImport`, `exportPasswordCsv`) —
  testés sans Flutter.
- L'écran d'import affiche le plan ; chaque ligne est décochable ; le coffre
  n'est sauvegardé qu'**une fois** à la fin (une seule écriture, zéro KDF).
  Un conflit n'écrase jamais : coché, il devient une entrée séparée.
- Les mots de passe ne sont **jamais** `trim()`és ; les lignes sans mot de
  passe, sans clé API, sans TOTP et sans attribut passkey sont ignorées et
  signalées (les lignes passkey portent leurs attributs `KPEX_PASSKEY_*` dans
  la note et sont conservées) ; les colonnes inconnues sont conservées en
  champs personnalisés — rien n'est perdu en silence.
- L'export est **en clair** par nature : l'app avertit avant d'écrire, et les
  champs que le format à 5 colonnes ne connaît pas (carte, identité, OTP,
  champs personnalisés) sont reportés dans la colonne `note`.
- **Les attributs passkey ne sont jamais exportés**, contrairement au reste :
  la clé privée d'un passkey *est* l'identifiant de connexion du compte, dans
  un fichier texte clair qui relève de la même classe de secret qu'une clé
  privée GnuPG. L'entrée, elle, est exportée — perdre la ligne perdrait son
  mot de passe, ce qui serait pire — et une ligne `passkey: withheld` dans la
  note, plus un décompte dans le dialogue d'export, empêchent que la perte ne
  soit silencieuse. Pour déplacer des passkeys entre coffres, passer par KDBX,
  qui transporte intactement les attributs `KPEX_PASSKEY_*`.

## Le fork `core/kdbx`

Fork de [kdbx.dart](https://github.com/authpass/kdbx.dart) v2.7.0 (**GPL-3.0**),
vendu dans l'arbre. Deux raisons, détaillées dans
[`core/kdbx/FORK.fr.md`](core/kdbx/FORK.fr.md) :

1. **Zéro C / zéro FFI.** L'amont dérive la clé via `argon2_ffi_base`, qui lie
   `libargon2` dynamiquement. Le fork le remplace par l'Argon2d pur Dart de
   `pointycastle`, seule implémentation restante et défaut de `KdbxFormat`.
2. **Conformité KDBX4.** L'amont écrivait des fichiers que seul lui savait
   relire (magic « v4 » maison, champs réservés au KDBX3 présents dans un fichier
   v4). Corrigé et validé contre `pykeepass` dans les deux sens
   (`core/kdbx/test/kdbx4_header_interop_test.dart`).

## Build et test

Installation rapide (serveur, app, extension) : [INSTALL.fr.md](INSTALL.fr.md).

Le script racine `build.sh` construit tous les composants, peut déployer l'app
sur smartphone (adb) et lancer le serveur et l'application :

```sh
./build.sh                 # build linux + android
./build.sh all             # tout : app (2 plateformes) + serveur + admin + extension + cli
./build.sh linux           # une seule cible (linux | android | android-aab | server | admin |
                           #   cli | extension | chrome | firefox | extension-source | deploy)
./build.sh cli             # mpvault → cli/bin/mpvault (autonome, sans SDK Dart à l'exécution)
./build.sh admin           # outil d'admin du serveur → server/bin/magicpassword-admin (comptes : list, purge)
./build.sh extension       # extension : dist/firefox/ + dist/chrome/ + .zip Chrome + .xpi Firefox + sources
./build.sh chrome          # paquet Chrome seul  → dist-artifacts/…-chrome.zip
./build.sh firefox         # paquet Firefox seul → dist-artifacts/…-firefox.xpi
./build.sh extension-source  # archive source propre → …-extension-source.tar.gz
./build.sh deploy          # APK release + installation sur smartphone (adb)
./build.sh run server      # lance le serveur de sync (port 8888)
./build.sh run app         # lance l'application Flutter
./build.sh needed          # vérifie les prérequis, ne construit rien
```

`./build.sh needed` coche ce qui est déjà installé (Flutter/Dart, les en-têtes
CMake + GTK 3 + libsecret, JDK + SDK Android, Node) et affiche la commande
d'installation pour votre distribution ; Flutter s'installe à la main
([installation manuelle](https://docs.flutter.dev/install/manual)).

Builds et tests par composant :

```sh
cd core      && dart pub get && dart test      # package core
cd core/kdbx && dart pub get && dart test      # fork kdbx
cd core      && dart analyze                  # 0 diagnostic (core + fork)

cd app       && flutter pub get && flutter test        # tests widget / unitaires
cd app       && flutter build linux --release          # binaire desktop

cd server    && dart pub get && dart test               # serveur de sync
cd cli       && dart pub get && dart test               # CLI mpvault (dont l'éditeur en mode brut)
cd extension && npm install && npm test && npm run build # extension navigateur
```

La CI (`.github/workflows/dart.yml`) lance `dart analyze`/`dart test` sur `core`
et `core/kdbx`, `flutter analyze`/`flutter test`/`flutter build` (linux +
android sur un runner Linux, windows sur un runner Windows) sur `app`,
`dart analyze`/`dart test` sur `server` et sur `cli`, et `typecheck`/`test`/`build`/
`package` (Chrome + Firefox)/`lint:firefox` sur `extension`, à chaque push.

**Versions.** Le numéro est dupliqué dans l'arbre (un fichier par composant,
plus les constantes affichées par l'UI et `--version`, plus le lock npm) :
`scripts/version.sh` est la seule façon de le modifier.

```sh
scripts/version.sh                       # tableau : app, serveur, cœur, extension
scripts/version.sh check                 # code 1 si divergence (utilisable en CI)
scripts/version.sh bump patch            # 0.8.1 → 0.8.2, tous les composants
scripts/version.sh bump 0.9.0 --only app --commit
```

Par défaut le nouveau numéro est incrémenté depuis la **plus haute** version
courante et appliqué partout, ce qui réaligne les composants ;
`--per-component` incrémente chacun depuis sa propre valeur. Les réécritures
sont ciblées (la contrainte `dbus: ^0.8.1` de `app/pubspec.yaml` reste intacte)
et vérifiées fichier par fichier.

**Publications.** Pousser un tag construit tout et le publie en Release GitHub,
à condition que tous les jobs soient verts :

```sh
git tag v1.0.0 && git push origin v1.0.0
```

La release porte, pour le tag `<V>` — par exemple `v1.0.0` :

| Artefact | Contenu |
|---|---|
| `magicpassword-<V>-linux-x64.tar.gz` | app de bureau |
| `magicpassword-<V>-windows-x64.zip` | app de bureau (décompresser, lancer `magicpassword.exe`) |
| `magicpassword-<V>.apk` | app Android |
| `magicpassword-sync-<V>-linux-x64.tar.gz` | binaire serveur autonome + `magicpassword-admin` (liste/purge des comptes) + unité systemd durcie |
| `magicpassword-sync-<V>-windows-x64.zip` | exe serveur + exe admin + `sqlite3.dll` |
| `magicpassword-mpvault-<V>-linux-x64.tar.gz` | la CLI `mpvault` |
| `magicpassword-mpvault-<V>-windows-x64.zip` | la CLI `mpvault` |
| `magicpassword-<V>-chrome.zip` | paquet Chrome Web Store |
| `magicpassword-<V>-firefox.xpi` | paquet Firefox |
| `magicpassword-<V>-extension-source.tar.gz` | sources de l'extension, pour la revue des stores (le paquet livré est minifié) |
| `SHA256SUMS` | sommes de contrôle — vérification : `sha256sum -c SHA256SUMS` |

Les archives de la CLI sont **autonomes** : aucun SDK Dart n'est nécessaire pour
les exécuter. Un tag contenant un `-` (`v1.0.0-rc1`) est publié en pré-release.

## Limites connues

À lire avant de généraliser au-delà du cœur :

- **X25519 maison non constant en temps.** L'escalier de Montgomery utilise des
  branches dépendantes du secret et de l'arithmétique `BigInt`. C'est acceptable
  pour l'usage actuel (clé dérivée localement du mot de passe maître, aucun
  canal hostile), mais **à remplacer par une implémentation validée** si le KEM
  hybride sert un jour à un échange **sur le réseau** — le blob de sync et la
  clé de groupe n'y passent pas : le premier est déjà encapsulé au repos, la
  seconde est une clé aléatoire transmise hors serveur.
- **`zxcvbn` 1.0.0** déclare `sdk: '>=2.12.0 <3.0.0'` (jamais mis à jour pour
  Dart 3) et embarque ~774 Ko de listes de fréquences, construites au premier
  `evaluate()` — **~30 ms une fois par isolat** (mesuré sur Dart VM x64), puis
  ~0,2 à 0,8 ms par évaluation. D'où `StrengthMeter.shared` (instance partagée,
  moteur paresseux) et `StrengthMeter.warmUp()` à appeler au démarrage, hors du
  thread UI. Sa classe `Feedback` n'étant pas exportée, elle est encapsulée dans
  `StrengthFeedback`. Les textes de suggestion de zxcvbn sont **en anglais**
  (les libellés de niveau, eux, sont en français) — la traduction est à la
  charge de l'app, voir `core/lib/vault/strength.dart`.
- **Champs personnalisés en clair dans le XML.** `setCustomField` écrit des
  `PlainValue` : seuls le mot de passe standard et la clé API sont en
  `ProtectedValue`. Le
  fichier entier étant chiffré, l'impact est nul au repos ; c'est une différence
  avec KeePassXC, qui marque « protégés » certains champs sensibles en mémoire.
- **Mot de passe maître retenu en RAM pendant la session déverrouillée** (app
  uniquement). Pour recharger le coffre de façon transparente après un pull de
  synchro (fichier remplacé sur le disque) au lieu de re-verrouiller l'app,
  `VaultController` retient le mot de passe maître en mémoire le temps de la
  session déverrouillée. Un coffre déverrouillé contient déjà la clé KDF et
  toutes les entrées déchiffrées en RAM : l'exposition ajoutée est donc
  négligeable. Le mot de passe est effacé au verrouillage et jamais persisté
  par le contrôleur (la copie dans le stockage sécurisé de la biométrie est une
  couche UI distincte, optionnelle).
- **Jeton de session de sync en clair dans `SharedPreferences`** (app). La
  conception E2E le rend inutilisable sans le fichier de coffre, mais
  `flutter_secure_storage` serait préférable ; le mot de passe serveur n'est
  jamais stocké. L'extension le garde dans `storage.local`, même compromis.

## Licence

**GPL-3.0-or-later** — le texte complet est dans [LICENSE](LICENSE).
Copyright © 2026 aginies.

### Pourquoi la GPL, et ce que ça impose

Le cœur dépend du fork `core/kdbx`, dérivé de
[kdbx.dart](https://github.com/authpass/kdbx.dart) v2.7.0 sous **GPL-3.0**
([`core/kdbx/LICENSE`](core/kdbx/LICENSE), © authpass). `core/pubspec.yaml` le
consomme par une dépendance de chemin (`path: kdbx`) : le package
`magicpassword_core`, et toute application, CLI ou serveur qui l'embarque, sont
donc des **œuvres dérivées** au sens de la GPL et doivent être distribués sous
GPL-3.0.

C'est la « décision A » retenue dès la conception : un gestionnaire de mots
de passe dont le format de coffre et le code crypto sont auditables par tous.

Concrètement, toute **distribution** d'un binaire (app mobile, desktop, CLI,
serveur, extension) doit :

- être accompagnée de ce `LICENSE` et de la mention de copyright ci-dessus ;
- mettre à disposition les **sources correspondantes** complètes, y compris le
  fork `core/kdbx` et tout changement de build ;
- signaler les modifications apportées au fork (déjà fait dans
  [`core/kdbx/FORK.fr.md`](core/kdbx/FORK.fr.md)) ;
- conserver les notices de licence des dépendances tierces.

Les dépendances du cœur sont permissives et donc compatibles avec la GPL :
`pqcrypto` (MIT), `pointycastle` (licence Bouncy Castle, de type MIT), `crypto`
(BSD-3-Clause), `zxcvbn` (MIT) ; celles du fork sont du même ordre (MIT,
BSD, Apache-2.0). Rien ici ne relève du conseil juridique — valider avec un
juriste avant toute distribution commerciale.

Un usage purement interne (sans distribution) n'entraîne aucune obligation de
publication des sources.
