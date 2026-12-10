import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import 'save_location.dart';

/// Fichier KDBX choisi par l'utilisateur (octets bruts).
class KdbxFileBytes {
  const KdbxFileBytes({required this.name, required this.bytes});

  /// Nom du fichier (affiché dans l'UI).
  final String name;

  /// Contenu binaire tel quel (enveloppe MPQ1 ou KDBX standard).
  final Uint8List bytes;
}

/// Sélecteur de fichier KDBX, surchargeable dans les tests.
typedef KdbxFilePicker = Future<KdbxFileBytes?> Function();

/// Ouvre le sélecteur de fichier et lit le KDBX choisi ; `null` si annulé.
///
/// L'extension ne préjuge de rien : un export KeePassXC en `.csv` renommé
/// `.kdbx` est refusé bien plus loin (parsing), pas ici.
Future<KdbxFileBytes?> pickKdbxFile() async {
  const group = XTypeGroup(
    label: 'KDBX',
    extensions: <String>['kdbx', 'keyx'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  return KdbxFileBytes(name: file.name, bytes: bytes);
}

/// Écrit une sauvegarde chiffrée du coffre et retourne son chemin.
///
/// Le contenu est l'enveloppe **MPQ1** du coffre (chiffrée, rouvrable avec
/// le mot de passe maître) — pas un KDBX standard : l'extension `.mpvault`
/// évite de promettre une ouverture par KeePassXC/KeePass.
///
/// Retourne `null` si l'utilisateur annule le dialogue.
Future<String?> writeKdbxFile(
  Uint8List bytes, {
  String? suggestedName,
  SaveLocationPicker? saveLocation,
  DateTime? now,
}) {
  final stamp = (now ?? DateTime.now()).toIso8601String().substring(0, 10);
  return writeBytesFile(
    bytes,
    suggestedName: suggestedName ?? 'magicpassword-$stamp.mpvault',
    saveLocation: saveLocation,
  );
}

/// Écrit [bytes] sur disque (pièce jointe, export binaire…) via le dialogue
/// « Enregistrer sous… » ; retourne le chemin écrit, `null` si annulé.
Future<String?> writeBytesFile(
  Uint8List bytes, {
  String? suggestedName,
  SaveLocationPicker? saveLocation,
}) async {
  final name = suggestedName ?? 'fichier';
  final path = await resolveSaveLocation(
    name,
    // Tous types : le dialogue propose le nom suggéré (extension incluse) et
    // laisse choisir l'emplacement — pièce jointe comme export KDBX.
    acceptedTypeGroups: const <XTypeGroup>[XTypeGroup(label: 'Fichier')],
    saveLocation: saveLocation,
    unique: true,
  );
  if (path == null) return null;

  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}
