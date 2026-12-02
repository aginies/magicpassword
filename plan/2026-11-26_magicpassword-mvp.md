# Plan — MagicPassword (MVP → complet)

> **Statut de ce document** : plan d'origine (2026-11-26), mis à jour pour
> refléter ce qui est réellement implémenté. Les écarts assumés sont signalés
> par « ⚠️ écart » et récapitulés dans la section
> [Écarts assumés](#écarts-assumés-entre-le-plan-et-le-code).
> Ce qui est fait : phase 1 (cœur du coffre) et la phase 2 complète (cœur +
> app Flutter : écrans, état, auto-verrouillage, biométrie, mode sombre) +
> le script de build multi-plateformes.

## Contexte
Projet vide (uniquement `info`). Objectif : gestionnaire de mots de passe Flutter
multi-plateformes, **100 % PQC** (au repos, synchro, partage), offline-first,
format interne KDBX4, avec les features simples sélectionnées : **TOTP,
auto-verrouillage, mètre de force, recherche, favoris, partage QR, mode sombre,
CLI**.

## Stack & décisions
- **Dart / Flutter** pour l'app (android, macos, linux, windows, web — comme `info`,
  iOS exclu pour l'instant).
- **`core/` : package Dart pur** (pas de Flutter) → partagé entre app et CLI,
  100 % testable. L'extension navigateur (TypeScript) est indépendante et
  réimplémente le nécessaire (WebCrypto + lib PQC JS) — elle ne peut pas
  importer de package Dart.
- **Format interne : KDBX4** (AES-256/ChaCha20, dérivation **Argon2d**) —
  conteneur standard ouvert, lu/écrit par le package `kdbx`.
  ⚠️ écart : le plan visait Argon2**id**, mais le format KDBX4/KeePass ne
  définit que l'Argon2**d** ; l'utiliser ailleurs rendrait le KDBX4 interne
  illisible par les logiciels tiers, ou imposerait un second KDF.
- **PQC partout** : hybride ML-KEM-768 + X25519 appliqué à :
  - **au repos** : la paire de clés KEM est dérivée du mot de passe maître
    (HKDF-SHA256 sur la sortie Argon2d) ; l'encapsulation produit la clé de
    session qui chiffre le fichier KDBX4 entier (AES-GCM) ;
  - **synchro** : le serveur ne stocke que le coffre chiffré PQC (E2E) ;
    clé de session hybride KEM sur le canal (au-dessus de TLS) ;
  - **partage QR** : échange de clés entre deux apps.
- **Cœur 100 % Dart pur, zéro C / zéro FFI** (surface d'attaque minimale,
  fonctionne partout y compris web) :

  | Primitive | Package | Note |
  |---|---|---|
  | ML-KEM-768 (PQC) | `pqcrypto` | Dart pur, FIPS 203 |
  | Argon2d (KDF) | `pointycastle` | ⚠️ écart : le plan disait Argon2id via `hashlib` ; `pointycastle` était déjà une dépendance (AES-GCM) et fournit l'Argon2d qu'impose le format KDBX4 |
  | AES-256-GCM | `pointycastle` | wrapper `core/lib/pqc/aes_gcm.dart` |
  | X25519 | **impl. maison** | `core/lib/pqc/x25519.dart`, RFC 7748, vecteurs testés — ⚠️ écart : le plan le prenait chez `pointycastle` ; non constant en temps, à remplacer avant tout échange réseau (phase 3/4) |
  | HKDF-SHA256 | **impl. maison** | `core/lib/pqc/hkdf.dart`, RFC 5869, vecteurs testés |
  | SHA-256, HMAC | `crypto` | Dart pur (clé composite KDBX4, HKDF) |
  | Format KDBX4 | **fork de `kdbx`** | `argon2_ffi_base` (C) remplacé par l'Argon2d pur Dart de `pointycastle` ; corrections de conformité KDBX4 — voir `core/kdbx/FORK.md` (GPL-3.0, décision A) |
  | Mètre de force | `zxcvbn` | ⚠️ écart : le plan citait `zxcvbnm` ; `zxcvbn` 1.0.0 retenu (Dart pur, sans dépendance). Jamais mis à jour pour Dart 3, ~774 Ko de listes, textes en anglais — voir `core/lib/vault/strength.dart` |
  | RNG | `dart:math` `Random.secure()` | clés, nonces, générateur de mots de passe |
  | TOTP | à choisir (phase 3) | rien d'arrêté à ce jour |

  - **Seul C du plan initial** : l'Argon2 du package `kdbx` (via FFI) →
    éliminé par le fork.
  - **Trade-off** : Argon2d en Dart pur est plus lent qu'en C (surtout sur
    web) ; coût payé une fois au déverrouillage (quelques secondes), acceptable.
- **Offline-first** : le fichier local est la source de vérité, sync serveur en
  push/pull (pas de temps réel).
- **TOTP** : compatible `otpauth://` (importable depuis Google Authenticator).
- **Force** : `zxcvbn` (port Dart), encapsulé dans `StrengthMeter` — le wrapper
  `StrengthFeedback` évite d'exposer un type interne du package.

## Structure du projet

⚠️ écart : le cœur n'a pas les répertoires `totp/`, `strength/` et `sharing/`
prévus ici — tout le non-crypto vit dans `core/lib/vault/` (dont
`vault/strength.dart`). Arborescence **réelle** à ce jour, suivie de ce qui
reste prévu :

```
magicpassword/
├── README.md        # architecture, format de l'enveloppe, licence
├── LICENSE          # GPL-3.0 (dépendance au fork kdbx)
├── .github/workflows/dart.yml   # CI : analyze + les deux suites de tests
├── core/            # package Dart pur « magicpassword_core »  ✅
│   ├── lib/pqc/     #   aes_gcm, hkdf, hybrid_kem, x25519       ✅
│   ├── lib/vault/   #   envelope, vault_file, entry, group,
│   │                #   generator, strength                     ✅
│   └── test/        #   102 tests (~2 s)                        ✅
├── core/kdbx/       # fork GPL-3.0 de kdbx.dart 2.7.0, 271 tests ✅
├── plan/            # ce document
├── app/             # Flutter app                          ✅ phase 2
│   ├── lib/ui/      #   écrans (déblocage, coffre, détail,
│   │                #   édition, réglages), thème clair/sombre
│   ├── lib/ui/widgets/  #   EntryTile, StrengthMeter
│   ├── lib/lock/    #   auto-verrouillage (inactivité)
│   ├── lib/state/   #   VaultController, Settings (SharedPreferences)
│   └── lib/sync/    #   client + service de sync (E2E)             ✅ phase 4
├── cli/             # CLI minimal (Dart, réutilise core/)   → phase 5
├── server/          # serveur de sync REST + SQLite (E2E)     ✅ phase 4
├── extension/       # extension navigateur MV3              → phase 5
└── build/build.sh   # build multi-plateformes (web/linux/
                     #   android)                            ✅
```

Le partage QR (phase 3) n'a pas encore de répertoire dédié : il réutilisera
`core/lib/pqc/` (KEM hybride) quand il sera écrit.

## Phases

### Phase 1 — Cœur du coffre (core/)  ✅ **fait**
- Modèle : groupes, entrées (titre, URL, utilisateur, mot de passe, notes,
  champs personnalisés, carte bancaire, identité).
- Lecture/écriture KDBX4, master password → **Argon2d** (⚠️ écart : pas
  Argon2id, le format KDBX4 ne définit que l'Argon2d).
- **Couche PQC au repos** : le fichier KDBX4 est encapsulé dans une couche
  chiffrée par KEM hybride (ML-KEM-768 + X25519) ; clé de session dérivée du
  mot de passe maître. L'en-tête de l'enveloppe est lié au tag AES-GCM (AAD),
  et `UnlockedVault.lock()` efface la clé KDF en mémoire.
- Générateur de mots de passe robustes.
- **Vérif** ✅ : tests unitaires (crypto, KEM, vecteurs RFC 7748/5869),
  round-trip ouvrir/modifier/sauvegarder, et test d'interopérabilité qui relit
  le KDBX4 interne par le chemin standard d'un tiers
  (`core/test/interop_test.dart`).

### Phase 2 — App MVP

**Partie « cœur » ✅ faite** (dans `core/`, sans Flutter) :

- **Recherche plein texte** ✅ (titre, URL, utilisateur, notes, tags, champs
  personnalisés ; multi-mots, insensible à la casse — `UnlockedVault.search`).
- **Favoris** ✅ côté modèle (flag `Entry.isFavorite`) ; la section épinglée
  reste à faire côté UI.
- **Générateur + mètre de force** ✅ (`PasswordGenerator`, `StrengthMeter`) ;
  l'affichage en direct reste à faire côté UI.
- **Détection des mots de passe réutilisés** ✅
  (`UnlockedVault.duplicatePasswords`, regroupement par empreinte SHA-256).
- CRUD entrées/groupes ✅ côté modèle (`Group.createEntry`, `createGroup`,
  suppression **vers la corbeille** KDBX4, suppression définitive en opt-in).
- Verrouillage ✅ côté cœur (`lock()`/`dispose()`) ; la minuterie
  d'inactivité reste à faire côté app.

**Partie « app Flutter » ✅ faite** (`app/`) :

- **Déverrouillage** ✅ : mot de passe maître + biométrie (empreinte/face,
  `local_auth` ; la clé de déchiffrement est en `flutter_secure_storage`,
  jamais le mot de passe maître) ; création du coffre au premier lancement.
- **Écran liste + CRUD** ✅ : recherche plein texte, favoris épinglés + tri
  alphabétique (onglet « Tous »), détection de doublons (filtre « Réutilisés »),
  filtres, création/édition/suppression d'entrées.
  ⚠️ écart : le tri titre/date/force et la gestion de groupes (supportés par le
  cœur) ne sont pas exposés dans l'UI.
- **Auto-verrouillage** ✅ : minuterie d'inactivité (2 min par défaut, réglable,
  désactivable) + verrouillage à l'arrière-plan ; `lock()` efface la clé KDF.
- **Mode sombre** ✅ : thème clair/sombre, suit le système par défaut, forçable.
- **Générateur + mètre de force** ✅ affichés en direct (édition + détail).
- **Réglages** ✅ : biométrie, auto-lock, thème, langue (perso
  `SharedPreferences`). ⚠️ écart : pas de « dernière entrée ».
- **Vérif** ✅ : 23 tests widget/unit sur `app/` (force, auto-lock, masquage par
  type, TOTP, partage QR, i18n, verrouillage) + builds web/linux réussis (CI).

### Phase 3 — TOTP + Partage QR ✅
- **TOTP** ✅ : code 6 chiffres en direct (compte à rebours circulaire),
  import `otpauth://`, core conforme RFC 6238 (HMAC-SHA1/256/512, Base32).
- **Partage QR** ✅ : protocole à 2 temps / 2 QR, zéro serveur
  (identité hybride ML-KEM-768 + X25519 → encapsulation → AES-256-GCM).
  Écran Envoyer/Recevoir : `mobile_scanner` (caméra) + `qr_flutter`,
  repli « Coller » (base64) sur web / sans caméra. Action « Partager »
  dans le détail (mdp / URI TOTP).
- **Vérif** ✅ : 11 tests TOTP (vecteurs RFC 6238), 8 tests QrShare
  (round-trip, mauvaise clé, altération), 2 tests app (partage).

### Phase 4 — Synchronisation ✅
- **Serveur REST** ✅ (Dart, `server/`) sur **SQLite** : tables `users` (auth,
  Argon2id + jeton de session) et `vaults` (blob chiffré PQC, version,
  timestamp, checksum). Le serveur ne stocke que du chiffré (E2E) : ni mot de
  passe maître, ni contenu en clair, ni clé de déchiffrement. Routes :
  `POST /api/register`, `POST /api/login`, `GET /api/vault`, `PUT /api/vault`
  (conflit = la plus récente gagne, 409 + blob courant).
- **Client offline-first** ✅ (`app/lib/sync/`) : push/pull au démarrage
  (sur le blob chiffré, **avant** le déverrouillage) et à la sauvegarde ;
  conflit = la plus récente gagne. Écran Réglages → Sync (connecter,
  synchroniser, déconnecter, alerte « serveur plus récent »).
- **Vérif** ✅ : 12 tests serveur (E2E sur HTTP), 17 tests client/service
  (serveur simulé par `MockClient`), round-trip réel client↔serveur validé.

### Phase 5 — Autofill + CLI
- **CLI** : `magicpassword get github`, `add`, `search` (réutilise core/).
- **Extension navigateur** (MV3, une seule codebase) : Chrome + Firefox
  (Edge/Brave compatibles Chromium) ; remplissage auto des formulaires de
  connexion, couche d'adaptation `chrome.*` / `browser.*`.
- **Mobile** : Android Autofill Service ; autres OS via presse-papiers
  sécurisé (effacement après 30 s).
- **Vérif** : fill manuel sur un site de test, commandes CLI en CI.

## Transverse (dès la phase 1)
- `build/build.sh` ✅ : build app web + linux + android (release par défaut,
  `--debug` possible), sortie collectée sous `build/dist/`. Shellcheck propre.
  Le build cli/serveur/extension sera ajouté quand ces cibles existeront
  (phases 4-5).
- **Test suite** ✅ : `dart test` sur core/ (107 tests : crypto, KDBX4, modèle
  typé, recherche, doublons, force, TOTP, partage QR) et sur le fork (271
  tests), **41 tests widget/unit sur `app/`** (force, auto-lock, masquage par
  type, TOTP, partage QR, i18n, verrouillage, sync), **12 tests sur `server/`**
  (E2E sur HTTP), **CI en place**
  (`.github/workflows/dart.yml` : `dart analyze`/`dart test` sur core + fork +
  server, et `flutter analyze`/`flutter test`/`flutter build` web+linux sur
  app, à chaque push).
- **Import/export** : CSV + KDBX (backup).
  ⚠️ **pas encore fait** — reporté (hors MVP app). Point de vigilance :
  les noms de champs carte/identité sont une convention MagicPassword non
  vérifiée contre un template de référence (voir la note de provenance dans
  `core/lib/vault/entry.dart`) ; c'est à trancher avant d'écrire un importateur.

## Écarts assumés entre le plan et le code

Récapitulatif des « ⚠️ écart » ci-dessus, avec la raison :

| Sujet | Plan | Réalisé | Pourquoi |
|---|---|---|---|
| KDF | Argon2**id** (`hashlib`) | Argon2**d** (`pointycastle`) | Le format KDBX4/KeePass ne définit que l'Argon2d ; sinon le KDBX4 interne serait illisible ailleurs, ou il faudrait un 2ᵉ KDF |
| X25519 | `pointycastle` | impl. maison (`core/lib/pqc/x25519.dart`) | Vecteurs RFC 7748 testés. **Non constant en temps** : à remplacer avant tout échange réseau (phases 3/4) |
| HKDF | `hashlib`/`pqcrypto` | impl. maison (`core/lib/pqc/hkdf.dart`) | RFC 5869, vecteurs testés, évite une dépendance |
| Mètre de force | `zxcvbnm` | `zxcvbn` 1.0.0 | Dart pur, sans dépendance ; jamais mis à jour pour Dart 3, ~774 Ko de listes, textes anglais — encapsulé dans `StrengthMeter`/`StrengthFeedback` |
| Layout de `core/lib` | `vault/`, `pqc/`, `totp/`, `strength/`, `sharing/` | `vault/` (dont `strength.dart`), `pqc/` | Moins de répertoires d'un seul fichier ; `totp/` et `sharing/` viendront en phase 3 |
| Suppression | non précisé | corbeille KDBX4 par défaut, définitif en opt-in | Comportement KeePass/KeePassXC ; évite la perte de données et les tombstones de sync involontaires |
| `build/build.sh` | phase 1-2 | ✅ fait (web/linux/android) | Créé en phase 2 (app) ; cli/serveur/extension à ajouter en phases 4-5 |
| Import/export CSV+KDBX | phase 2 | ⚠️ reporté | Hors MVP app ; à trancher (convention des champs carte/identité) avant d'écrire un importateur |

## Ordre de validation
1. Phase 1 ✅ : round-trip du fichier encapsulé PQC + tests crypto/KEM +
   interopérabilité du KDBX4 interne vérifiée.
2. Phase 2 ✅ : cœur (modèle typé, recherche, doublons, force, corbeille) +
   app (déverrouillage, CRUD, auto-lock, biométrie, mode sombre) ; builds
   web/linux/android OK.
3. Phase 3 ✅ : TOTP valide (vecteurs RFC 6238) + partage QR par 2 temps
   (mobile_scanner + qr_flutter, repli collage sur web).
4. Phase 4 ✅ : serveur REST + SQLite (E2E) + client offline-first (push/pull,
   conflit « la plus récente gagne ») ; round-trip client↔serveur validé.
5. Phase 5 : autofill navigateur + CLI fonctionnels.
