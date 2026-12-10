import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'save_location.dart';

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
  final path = await resolveSaveLocation(
    name,
    acceptedTypeGroups: const <XTypeGroup>[
      XTypeGroup(label: 'CSV', extensions: <String>['csv']),
    ],
    saveLocation: saveLocation,
  );
  if (path == null) return null;

  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(csv, flush: true, encoding: utf8);
  return file.path;
}

