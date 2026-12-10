/// Import / export KDBX — interchange avec les autres gestionnaires.
///
/// ## Export
///
/// L'export **chiffré et sans perte** du coffre est le fichier du coffre
/// lui-même ([UnlockedVault.save] produit l'enveloppe MPQ1 chiffrée) : il se
/// rouvre avec le mot de passe maître via [VaultFile.open]. L'app l'écrit
/// tel quel sur le disque (« Export KDBX ») ; le cœur n'a rien à ajouter.
///
/// ## Import
///
/// [parseKdbxForImport] lit un fichier choisi par l'utilisateur :
///
/// - un coffre MagicPassword (enveloppe `MPQ1`, magic des 4 premiers octets)
///   → [VaultFile.open] ;
/// - un KDBX standard (3.x / 4.x, export KeePassXC, KeePass, Strongbox, …)
///   → `KdbxFormat.read` + mot de passe (chemin KDF standard du fork, le
///   même que celui de tout logiciel tiers — voir `core/test/interop_test`).
///
/// Chaque entrée du fichier source est **photographiée** (champs typés via
/// [EntryField], champs personnalisés, favori) : le fichier source peut être
/// refermé dès le retour de [parseKdbxForImport]. La corbeille du fichier
/// source est ignorée (ce ne sont pas des entrées vivantes).
///
/// La fusion avec le coffre existant passe par [planImport] (ajouts /
/// doublons / conflits) comme pour l'import CSV : [KdbxImportEntry] se
/// convertit en [ImportedEntry] via [KdbxImportEntry.toImportedEntry].
library;

import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';

import '../import/import_plan.dart';
import '../import/password_csv.dart' show ImportedEntry;
import 'envelope.dart';
import 'entry.dart';
import 'vault_file.dart';

/// Échec d'ouverture du fichier importé.
///
/// [wrongPassword] distingue « mot de passe incorrect » (ou session KEM
/// invalide pour une enveloppe MPQ1) de « fichier illisible / format inconnu »
/// : l'app affiche un message adapté plutôt qu'un générique.
class KdbxImportException implements Exception {
  const KdbxImportException({required this.wrongPassword, required this.message});

  /// `true` si le mot de passe (ou l'enveloppe) a été refusé.
  final bool wrongPassword;

  final String message;

  @override
  String toString() => 'KdbxImportException($message)';
}

/// Une entrée du fichier importé, photographiée.
///
/// Wrapper jetable comme [Entry] : les valeurs sont copiées à la lecture, le
/// fichier source n'a plus besoin d'être ouvert quand l'entrée est écrite
/// (peu après) dans le coffre de destination.
class KdbxImportEntry {
  const KdbxImportEntry({
    required this.title,
    required this.url,
    required this.username,
    this.password,
    this.notes = '',
    this.apiKey = '',
    this.otpAuth = '',
    this.entryType = '',
    this.tags = '',
    this.fields = const <EntryField, String>{},
    this.customFields = const <String, String>{},
    this.attachments = const <EntryAttachment>[],
    this.isFavorite = false,
  });

  final String title;
  final String url;
  final String username;
  final String? password;
  final String notes;
  final String apiKey;

  /// Chaîne `otpauth://…` si présente.
  final String otpAuth;

  /// Valeur persistée du champ `EntryType` (`''` si absente).
  final String entryType;
  final String tags;

  /// **Tous** les champs typés ([EntryField.values]), valeurs vides incluses
  /// — c'est cette carte qui est écrite telle quelle à l'import (carte
  /// bancaire, identité, GnuPG, passkey… : rien ne se perd).
  final Map<EntryField, String> fields;

  /// Champs personnalisés (tout ce qui n'est pas un champ typé).
  final Map<String, String> customFields;

  /// Pièces jointes (binaires KDBX) : nom + octets photographiés. Sans
  /// elles, les fichiers importés de KeePassXC seraient « perdus » à
  /// l'import — le motif même de l'exposition des binaires sur [Entry].
  final List<EntryAttachment> attachments;

  final bool isFavorite;

  /// Vue [ImportedEntry] pour la classification [planImport] (clé
  /// hôte+utilisateur, comparaison de mot de passe) et l'affichage.
  ImportedEntry toImportedEntry() => ImportedEntry(
    title: title,
    url: url,
    username: username,
    password: password ?? '',
    notes: notes,
    apiKey: apiKey,
    otpAuth: otpAuth,
    entryType: entryType,
    customFields: customFields,
  );
}

/// Fichier importé : nom + entrées vivantes (corbeille exclue).
class KdbxImportFile {
  const KdbxImportFile({required this.name, required this.entries});

  /// Nom de la base de données source (affiché dans l'UI).
  final String name;

  final List<KdbxImportEntry> entries;
}

/// Lit [bytes] (coffre MagicPassword MPQ1 **ou** KDBX standard 3.x/4.x) avec
/// [password] et photographie les entrées vivantes.
///
/// Lève [KdbxImportException] si le mot de passe est refusé ou le fichier
/// illisible ; [WrongPasswordException] / [CorruptVaultException] sont
/// normalisées. Le KDF d'un KDBX standard (Argon2) peut prendre ~1 s :
/// l'appelant doit l'annoncer (écran occupé), comme pour [VaultFile.open].
Future<KdbxImportFile> parseKdbxForImport(
  Uint8List bytes,
  String password,
) async {
  if (_isMpq1(bytes)) {
    return _importEnvelope(bytes, password);
  }
  return _importStandardKdbx(bytes, password);
}

bool _isMpq1(Uint8List bytes) {
  if (bytes.length < Envelope.magic.length) return false;
  for (var i = 0; i < Envelope.magic.length; i++) {
    if (bytes[i] != Envelope.magic[i]) return false;
  }
  return true;
}

Future<KdbxImportFile> _importEnvelope(Uint8List bytes, String password) async {
  final UnlockedVault vault;
  try {
    vault = await VaultFile.open(bytes, password);
  } on WrongPasswordException catch (e) {
    throw KdbxImportException(
      wrongPassword: true,
      message: e.message,
    );
  } on UnsupportedVaultException catch (e) {
    throw KdbxImportException(wrongPassword: false, message: e.message);
  } on CorruptVaultException catch (e) {
    throw KdbxImportException(wrongPassword: false, message: e.message);
  }
  try {
    // `vault.entries` exclut déjà la corbeille.
    return KdbxImportFile(
      name: vault.name,
      entries: vault.entries.map(_snapshotEntry).toList(growable: false),
    );
  } finally {
    vault.lock();
  }
}

Future<KdbxImportFile> _importStandardKdbx(
  Uint8List bytes,
  String password,
) async {
  // Signature KDBX : 03 D9 A2 9A | 67 FB 4B B5, puis version (u16 mineur,
  // u16 majeur). Needed below to classify KDBX3 decryption failures.
  final isKdbx3 = bytes.length > 11 &&
      bytes[0] == 0x03 &&
      bytes[1] == 0xD9 &&
      bytes[2] == 0xA2 &&
      bytes[3] == 0x9A &&
      bytes[4] == 0x67 &&
      bytes[5] == 0xFB &&
      bytes[6] == 0x4B &&
      bytes[7] == 0xB5 &&
      (bytes[10] | (bytes[11] << 8)) == 3;

  final KdbxFile file;
  try {
    file = await KdbxFormat().read(
      bytes,
      Credentials(ProtectedValue.fromString(password)),
    );
  } on KdbxInvalidKeyException catch (e) {
    throw KdbxImportException(wrongPassword: true, message: '$e');
  } on KdbxCorruptedFileException catch (e) {
    // KDBX4 : le hash d'en-tête porte sur des octets en CLAIR et le HMAC du
    // corps valide la clé — une corruption ici est une vraie corruption.
    // KDBX3 : pas de hash d'en-tête vérifié avant déchiffrement ; un mauvais
    // mot de passe produit du bruit → échec du hash de blocs, identique à
    // une corruption. Sur signature KDBX3 valide, le mauvais mot de passe
    // est de loin la cause la plus probable : on le signale comme tel
    // (message adouci au cas où le fichier serait réellement illisible).
    throw KdbxImportException(
      wrongPassword: isKdbx3,
      message: isKdbx3 ? 'wrong password or unreadable file: $e' : '$e',
    );
  } on KdbxUnsupportedException catch (e) {
    throw KdbxImportException(wrongPassword: false, message: '$e');
  } on KdbxException catch (e) {
    // Un KDBX4 avec le mauvais mot de passe échoue sur le HMAC de l'en-tête
    // ou sur le déchaînenement du flux interne : le fork lève des exceptions
    // variées selon le point d'échec. Sans signal plus fin, tout échec de
    // lecture sur un fichier dont la signature KDBX est valide est traité
    // comme « mot de passe incorrect » — le cas quasi certain ici.
    throw KdbxImportException(wrongPassword: true, message: '$e');
  } catch (e) {
    throw KdbxImportException(
      wrongPassword: false,
      message: 'unreadable KDBX file: $e',
    );
  }

  try {
    final name = file.body.meta.databaseName.get() ?? '';
    // La corbeille (et ses sous-groupes) est exclue : ce ne sont pas des
    // entrées vivantes. `file.recycleBin` résout l'UUID des métadonnées.
    final trash = file.recycleBin;
    final trashGroups = trash == null
        ? <KdbxGroup>{}
        : trash.getAllGroups().toSet();
    final entries = <KdbxImportEntry>[];
    for (final group in file.body.rootGroup.getAllGroups()) {
      if (trashGroups.contains(group)) continue;
      for (final kdbxEntry in group.entries) {
        entries.add(_snapshotKdbxEntry(kdbxEntry));
      }
    }
    return KdbxImportFile(name: name, entries: entries);
  } finally {
    // Les valeurs sont déjà photographiées (copies) : on referme le fichier
    // pour libérer ses subscriptions de stream.
    file.dispose();
  }
}

/// Photographie une entrée typée du coffre courant (coffre MPQ1).
///
/// Privé : seule la lecture d'un fichier KDBX a besoin de photographier une
/// entrée, et rien hors de ce fichier n'a à construire un [KdbxImportEntry].
KdbxImportEntry _snapshotEntry(Entry entry) => _snapshotKdbxEntry(entry.kdbxEntry);

/// Photographie une entrée KDBX brute : tous les champs typés ([EntryField]
/// couvre carte, identité, GnuPG, passkey…), les champs personnalisés et le
/// favori. Les [ProtectedValue] sont déjà déchiffrées à la lecture.
KdbxImportEntry _snapshotKdbxEntry(KdbxEntry source) {
  final fields = <EntryField, String>{};
  for (final field in EntryField.values) {
    final value = source.getString(field.key)?.getText();
    if (value != null && value.isNotEmpty) fields[field] = value;
  }

  // `Favorite` n'est pas un [EntryField] mais est traité à part (flag
  // `isFavorite`) : exclure sa clé des champs personnalisés, sinon la valeur
  // brute ('True' de KeePassXC) serait réécrite par EntryDraft.applyTo par-
  // dessus du flag et laisserait un champ parasite « Favorite=True ».
  final favoriteKey = KdbxKey('Favorite').key.toLowerCase();
  final standardKeys = <String>{
    for (final field in EntryField.values) field.key.key.toLowerCase(),
    favoriteKey,
  };
  final custom = <String, String>{};
  for (final entry in source.stringEntries) {
    final key = entry.key;
    if (standardKeys.contains(key.key.toLowerCase())) continue;
    final text = entry.value?.getText();
    if (text == null || text.isEmpty) continue;
    custom[key.key] = text;
  }

  String text(EntryField field) => fields[field] ?? '';

  // KeePass/KeePassXC stockent « True » (majuscule), le coffre MPQ1 « true »
  // (minuscule) : comparaison insensible à la casse, sinon les favoris
  // KeePassXC seraient perdus à l'import.
  final favorite =
      source.getString(KdbxKey('Favorite'))?.getText()?.toLowerCase() ==
      'true';

  final attachments = <EntryAttachment>[
    for (final binary in source.binaryEntries)
      EntryAttachment(name: binary.key.key, bytes: binary.value.value),
  ];

  return KdbxImportEntry(
    title: text(EntryField.title),
    url: text(EntryField.url),
    username: text(EntryField.username),
    password: fields[EntryField.password],
    notes: text(EntryField.notes),
    apiKey: text(EntryField.apiKey),
    otpAuth: fields[EntryField.otpAuth] ?? '',
    entryType: text(EntryField.entryType),
    tags: text(EntryField.tags),
    fields: Map.unmodifiable(fields),
    customFields: Map.unmodifiable(custom),
    attachments: List.unmodifiable(attachments),
    isFavorite: favorite,
  );
}