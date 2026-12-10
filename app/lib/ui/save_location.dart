import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Choix de l'emplacement d'enregistrement (surchargeable dans les tests).
typedef SaveLocationPicker = Future<String?> Function(String suggestedName);

/// Vrai sur Android/iOS : le dialogue « Enregistrer sous… » n'y existe pas,
/// l'app écrit donc seule dans son espace documentaire.
bool get _isMobileSavePlatform =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Dialogue « Enregistrer sous… » filtré par [acceptedTypeGroups], `null` si
/// l'utilisateur annule.
Future<String?> pickSaveLocation(
  String suggestedName, {
  required List<XTypeGroup> acceptedTypeGroups,
}) async {
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: acceptedTypeGroups,
  );
  return location?.path;
}

/// Chemin d'écriture retenu pour [suggestedName], ou `null` si l'utilisateur
/// a annulé.
///
/// Partagé par l'export CSV et l'export binaire (pièce jointe, sauvegarde
/// KDBX) : le dialogue, son filtrage par type, le repli mobile et le
/// suffixe anti-écrasement n'ont de raison de vivre qu'une fois.
///
/// Deux pièges couverts ici :
/// - un trousseau/plugin absent lève `UnimplementedError` ou
///   `MissingPluginException` : traité comme une annulation plutôt que de
///   faire échouer l'export ;
/// - l'annulation **explicite** ne devine jamais d'emplacement à la place de
///   l'utilisateur — seul le repli mobile (où le dialogue n'existe pas)
///   choisit un chemin, et encore pas quand un `saveLocation` de test est
///   injecté.
///
/// [unique] ajoute un suffixe numérique si le chemin existe déjà : le repli
/// mobile écrit sans dialogue, un nom à date seule écraserait silencieusement
/// un export du même jour. L'export CSV ne le demande pas (son nom borne déjà
/// le contenu), l'export binaire si.
Future<String?> resolveSaveLocation(
  String suggestedName, {
  required List<XTypeGroup> acceptedTypeGroups,
  SaveLocationPicker? saveLocation,
  bool unique = false,
}) async {
  final picker =
      saveLocation ??
      (name) => pickSaveLocation(
        name,
        acceptedTypeGroups: acceptedTypeGroups,
      );

  String? path;
  try {
    path = await picker(suggestedName);
  } on UnimplementedError {
    path = null;
  } on MissingPluginException {
    path = null;
  }

  if (path == null) {
    if (!_isMobileSavePlatform || saveLocation != null) return null;
    final dir = await getApplicationDocumentsDirectory();
    path = p.join(dir.path, suggestedName);
    if (unique) path = await _uniquePath(path);
  }
  return path;
}

/// Suffixe numérique si [path] existe déjà (`rapport.csv` → `rapport-2.csv`).
Future<String> _uniquePath(String path) async {
  if (!await File(path).exists()) return path;
  final dir = p.dirname(path);
  final base = p.basenameWithoutExtension(path);
  final ext = p.extension(path);
  for (var i = 2;; i++) {
    final candidate = p.join(dir, '$base-$i$ext');
    if (!await File(candidate).exists()) return candidate;
  }
}