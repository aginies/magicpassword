# MagicPassword — package core (`magicpassword_core`)

Le cœur de [MagicPassword](../README.fr.md), en **Dart pur** : zéro C, zéro
FFI. Le modèle du coffre, la lecture/écriture KDBX4 et l'enveloppe
post-quantique vivent ici ; l'application Flutter ([`../app`](../app)), le
serveur de sync ([`../server`](../server)) et l'extension navigateur
([`../extension`](../extension)) sont des couches fines au-dessus des mêmes
formats.

[English](README.md) · **Français**

## Ce que fournit le package

Tout est exporté par `package:magicpassword_core/magicpassword_core.dart` (la
doc de la bibliothèque liste chaque symbole) :

- **Coffre** — `VaultFile` (créer / ouvrir / sauver un `.mpvault`),
  `UnlockedVault` (coffre déverrouillé en mémoire ; la sauvegarde ne relance
  aucun KDF, `lock()` efface la clé KDF), `Envelope` / `EnvelopeHeader` (le
  format binaire `MPQ1`), `VaultConfig` (durcissement du KDF). Trois exceptions
  à intercepter : `WrongPasswordException`, `CorruptVaultException`,
  `UnsupportedVaultException`.
- **Modèle typé** — `Entry` (champs standard KDBX4, carte bancaire, identité,
  attributs de passkey, champs personnalisés, favori), `Group` (sous-groupes,
  entrées, CRUD, corbeille KDBX4), `EntryType`, `EntryField`.
- **Recherche / doublons** — `UnlockedVault.search` (plein texte multi-mots) et
  `UnlockedVault.duplicatePasswords` (mots de passe réutilisés, groupés).
- **Outils** — `PasswordGenerator`, `StrengthMeter` (zxcvbn → `StrengthResult`,
  `StrengthLevel`, `StrengthFeedback`), `OtpAuth` (parsing TOTP/HOTP +
  `OtpAlgorithm`), `QrShare` (partage de secret sans serveur).
- **Import / export** — `parsePasswordCsv` / `exportPasswordCsv` (Chrome, Edge,
  Firefox, Safari, Bitwarden, KeePass) renvoyant `ImportedEntry` /
  `CsvImportResult`, `planImport` (classement ajout / doublon / conflit avant
  toute écriture).
- **Primitives crypto** — `HybridKem` (ML-KEM-768 + X25519), `X25519`
  (RFC 7748), `Hkdf` (RFC 5869), `AesGcm` (AES-256-GCM).

Les échappatoires vers l'API basse sont `Entry.kdbxEntry` et `Group.kdbxGroup`.

## Format

Un fichier `.mpvault` est **un fichier KDBX4 entier, enveloppé** dans une couche
post-quantique, et un seul KDF tourne à l'ouverture (voir la section
architecture du [README racine](../README.fr.md) (*Le coffre : comment ça marche*)).
Trois conséquences pour l'API :

- le mot de passe maître n'atteint jamais le KDBX4 interne : la clé composite
  est dérivée une fois, puis scindée en graine du KEM et clé KDBX interne ;
- sauver un `UnlockedVault` modifié est bon marché (aucun KDF) — l'app sauve à
  chaque édition et pousse le blob obtenu ;
- `Envelope` lie son en-tête en données additionnelles AES-GCM : un en-tête
  trafiqué échoue avant le déchiffrement.
- l'en-tête n'est pas **digne de confiance** pour autant : le KDF tourne avant
  l'authentification, donc `open` refuse des paramètres hors bornes
  (8 Mio–512 Mio, 1–10 itérations, 1–4 fils) avant de dériver quoi que ce soit —
  sinon un fichier forgé réclamerait 1 Gio et des minutes de CPU gratis ;
- **un fichier hostile ne plante jamais** : `open` convertit tout échec de
  lecture (en-tête tronqué, longueur de bloc forgée, KDBX4 illisible derrière
  une enveloppe valide) en l'une des trois exceptions typées ci-dessus.

## Conventions

- **Vide = absent** — écrire `''` (ou `null` pour `password` / `otpAuth`)
  supprime le champ ; lire un champ absent renvoie `''` / `null`. Une seule
  règle pour tous les champs : un champ vidé dans le formulaire ne stocke jamais
  de chaîne vide.
- **Une seule table de champs** — `EntryField` est la liste unique des champs
  texte : `Entry.readField` / `Entry.writeField` la parcourent, tout comme le
  brouillon du formulaire dans l'app. Ajouter un champ = une valeur d'enum
  **plus** son getter/setter typé sur `Entry` ; rien d'autre à resynchroniser.
- **Valeurs protégées** — `password`, `apiKey` et les attributs de passkey
  KeePassXC (identifiant, user handle, clé privée) sont stockés en
  `ProtectedValue` (chiffrés au repos dans le fichier) ; tous les autres champs
  sont en clair, lisibles par n'importe quel outil KDBX4.
- **Clés non standard** — les champs KDBX4 standard sont `Title`, `UserName`,
  `Password`, `URL`, `Notes` ; les blocs carte/identité, `Tags`, `Favorite`,
  `EntryType` et `ApiKey` sont des conventions MagicPassword, documentées dans
  `lib/vault/entry.dart` et figées par un test d'interopérabilité.

## Arborescence

```
core/
├── lib/
│   ├── magicpassword_core.dart  # surface publique (exports + doc)
│   ├── pqc/                     # KEM hybride, X25519, HKDF, AES-GCM
│   ├── vault/                   # envelope, vault, entry, group, generator,
│   │                            # strength, totp, qr_share
│   └── import/                  # parsing CSV navigateurs, plan de fusion, export
├── kdbx/                        # fork GPL-3.0 de kdbx.dart (voir kdbx/FORK.md)
├── tool/                        # scripts de dev (voir ci-dessous)
└── test/                        # tests unitaires + interop
```

Deux scripts vivent dans `tool/` et s'exécutent à la main :

- `dart run tool/gen_test_vault.dart <sortie.mpvault>` écrit le coffre à
  contenu connu que lisent les tests de l'extension TypeScript
  (`extension/test/interop.test.ts` — c'est avec lui qu'on régénère la fixture
  si le format change) ;
- `dart run tool/bench_vault.dart [entrées] [--kdf=fast]` mesure `create`,
  `open`, `save` et `search` sur un coffre synthétique. La CI l'exécute dans un
  job non bloquant pour que les chiffres restent visibles ; à lancer avant et
  après toute modification de la crypto ou de la recherche.

`kdbx/` est un **fork**, pas une dépendance interchangeable : `FORK.md`
documente chaque divergence avec l'amont et sa raison, et ses options
d'analyse imposent une politique zéro diagnostic.

## Build et tests

```sh
dart pub get
dart analyze            # 0 diagnostic (ce package + le fork)
dart test               # tests unitaires + interop
```

La CI (`.github/workflows/dart.yml`) lance `dart analyze` et `dart test` sur ce
package et sur `core/kdbx` à chaque push.

## Limites connues

La section *Limites connues* du README racine couvre ce que ce package ne
garantit **pas** (clés KDBX non standard, champs personnalisés en clair,
convention de stockage TOTP). Ces choix sont délibérés et documentés à l'endroit
du code qu'il faudrait modifier.
