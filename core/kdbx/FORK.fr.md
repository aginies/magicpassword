# kdbx fork (MagicPassword)

[English](FORK.md) · **Français**

Fork de [kdbx 2.7.0](https://github.com/authpass/kdbx.dart) (GPL-3.0, © authpass).

## Ce qui change

- **Zéro C / zéro FFI** : la dépendance `argon2_ffi_base` (lien dynamique
  vers `libargon2`) est supprimée.
  - `lib/src/internal/argon2.dart` : interface `Argon2` + `Argon2Arguments`
    (surface d'API identique à celle d'`argon2_ffi_base`, sans FFI).
  - `lib/src/internal/pointycastle_argon2.dart` : implémentation pure Dart
    (pointycastle `Argon2BytesGenerator`) — déjà présente en amont, elle est
    maintenant la seule implémentation et le défaut de `KdbxFormat`.
- `bin/` et `example/` supprimés (le binaire utilisait `argon2_ffi_base`).
- `pubspec.yaml` : dépendances `argon2_ffi_base` et `args` retirées.
- Tests : `test/internal/test_utils.dart` utilise `KdbxFormat()` (Argon2
  pointycastle) au lieu de l'implémentation FFI.

## Analyse statique : baseline à zéro

`dart analyze` ne doit renvoyer **aucun diagnostic** dans ce fork — la CI de la
racine l'exige. Les 21 infos héritées de l'amont ont donc été traitées :

- 15 × `deprecated_member_use` : `.text` remplacé par `.innerText` sur les nœuds
  XML. C'est équivalent au mot près — dans `xml` 6.6.1, `XmlValueBase.text` est
  défini comme `XmlStringExtension(this).innerText` (`lib/src/xml/mixins/
  has_value.dart`). Surtout pas `.value`, qui ne renvoie que le texte des
  enfants directs et changerait le comportement.
- 3 × `directives_ordering` et 2 × `unnecessary_import` : imports réordonnés /
  redondants retirés, sans effet sur le code.
- 1 × `library_private_types_in_public_api` : **levé ponctuellement** par un
  `// ignore:` commenté sur `KdbxBody.writeV4` (`lib/src/kdbx_format.dart`),
  qui prend un `_KeysV4` privé. Corriger exigerait de renommer une méthode
  publique ou de rendre `_KeysV4` public : autant écarter le fork de l'amont
  pour rien, la méthode n'étant appelée que depuis sa propre bibliothèque.

Règle pour la suite : toute modification du fork doit laisser `dart analyze`
vide. Un nouveau `// ignore:` doit être ponctuel et commenté — pas de règle
désactivée globalement dans `analysis_options.yaml`.

## Corrections de conformité KDBX4

Le fork amont écrivait des fichiers que seul lui pouvait relire. Corrigé ici,
validé contre `pykeepass` 4.2 dans les deux sens :

- **En-tête** (`lib/src/kdbx_header.dart`) : un « magic v4 » maison
  (`0x04DBAB67` + major/minor + u16 réservé) avait été introduit ; il est
  supprimé. Tous les fichiers, KDBX3 comme KDBX4, commencent désormais par
  `FileMagic` (`0x9AA2D903`), `Sig2Kdbx` (`0xB54BFB67`), minor (u16), major
  (u16) — disposition de `KdbxFile.ReadHeader` (KeePass 2.x).
- **Champs d'en-tête réservés au KDBX3** : `TransformSeed` (5),
  `TransformRounds` (6), `ProtectedStreamKey` (8), `StreamStartBytes` (9),
  `InnerRandomStreamID` (10) ne sont plus écrits dans un fichier KDBX4 (ils
  provoquent un rejet immédiat chez KeePassXC/pykeepass). En KDBX4 les
  paramètres AES-KDF vivent dans `KdfParameters` (11). Corollaire : la
  conversion v3 → v4 (`KdbxHeader.upgrade`) supprime ces champs, et le
  KDBX4 produit est standard (`test/kdbx4_header_interop_test.dart`).
- **Argon2** : le KDF KDBX4 est l'**Argon2d** (type 0), seule variante du
  format KeePass. La mémoire `M` du header est en **octets** et est divisée
  par 1024 (taille de bloc Argon2) avant l'appel — commenté dans
  `key_encrypter_kdf.dart`.
- `lib/kdbx.dart` exporte aussi `ReaderHelper` / `WriterHelper` (nécessaires
  pour appeler `KdbxHeader.read` depuis l'extérieur).

## Provenance

Code amont : https://github.com/authpass/kdbx.dart (tag v2.7.0).
Licence : GPL-3.0, voir `LICENSE`.

Le projet MagicPassword dans son ensemble est sous GPL-3.0-or-later : ce fork
est consommé par `core/` via une dépendance de chemin, ce qui fait du package et
de toute application l'embarquant une œuvre dérivée. Voir le `LICENSE` à la
racine du dépôt et la section « Licence » du [`README.fr.md`](../../README.fr.md).
