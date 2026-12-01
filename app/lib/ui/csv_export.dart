import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Choix de l'emplacement d'enregistrement (surchargeable dans les tests).
typedef SaveLocationPicker = Future<String?> Function(String suggestedName);

/// Écrit un CSV sur le disque et retourne son chemin.
///
/// Fonction pure en entrées/sorties — aucun widget, aucun état — pour rester
/// testable. Le CSV est **en clair** : c'est à l'appelant de prévenir
/// l'utilisateur.
///
/// Retourne `null` si l'utilisateur annule le dialogue « Enregistrer sous… ».
Future<String?> writeCsvFile(
  String csv, {
  String? suggestedName,
  SaveLocationPicker? saveLocation,
  DateTime? now,
}) async {
  final stamp = (now ?? DateTime.now()).toIso8601String().substring(0, 10);
  final name = suggestedName ?? 'magicpassword-$stamp.csv';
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
  await file.writeAsString(csv, flush: true, encoding: utf8);
  return file.path;
}

bool get _isMobile =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

Future<String?> _pickSaveLocation(String suggestedName) async {
  const typeGroup = XTypeGroup(label: 'CSV', extensions: <String>['csv']);
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: const <XTypeGroup>[typeGroup],
  );
  return location?.path;
}
