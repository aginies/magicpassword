import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Choix de l'emplacement d'enregistrement (surchargeable dans les tests).
typedef SaveLocationPicker = Future<String?> Function(String suggestedName);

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

/// Écrit un fichier binaire (export KDBX chiffré) et retourne son chemin.
///
/// Même plomberie que `writeCsvFile` (dialogue « Enregistrer sous… », repli
/// mobile) mais en octets — le contenu est **chiffré**, aucune mise en garde
/// « fichier en clair » n'est nécessaire.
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
    suggestedName: suggestedName ?? 'magicpassword-$stamp.kdbx',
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
  final picker = saveLocation ?? _pickSaveLocation;

  String? path;
  try {
    path = await picker(name);
  } on UnimplementedError {
    path = null;
  } on MissingPluginException {
    path = null;
  }

  if (path == null) {
    // Annulation explicite : on ne devine pas d'emplacement à la place de
    // l'utilisateur (sauf sur mobile, où le dialogue n'existe pas).
    if (!_isMobile || saveLocation != null) return null;
    final dir = await getApplicationDocumentsDirectory();
    path = p.join(dir.path, name);
  }

  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

bool get _isMobile =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

Future<String?> _pickSaveLocation(String suggestedName) async {
  // Tous types : le dialogue propose le nom suggéré (extension incluse) et
  // laisse choisir l'emplacement — pièce jointe comme export KDBX.
  const typeGroup = XTypeGroup(label: 'Fichier');
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: const <XTypeGroup>[typeGroup],
  );
  return location?.path;
}