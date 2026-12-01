import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

/// Contenu d'un fichier CSV choisi par l'utilisateur.
class CsvFile {
  const CsvFile({required this.name, required this.content});

  /// Nom du fichier (affiché dans le récapitulatif).
  final String name;

  /// Contenu décodé (voir [decodeCsv]).
  final String content;
}

/// Sélecteur de fichier, surchargeable dans les tests.
typedef CsvFilePicker = Future<CsvFile?> Function();

/// Décode le contenu d'un CSV : UTF-8 strict, avec repli latin-1.
///
/// Les navigateurs exportent en UTF-8 ; un CSV retravaillé dans Excel/Windows
/// arrive souvent en latin-1. Sans repli, tout accent devient illisible (ou le
/// décodage échoue).
String decodeCsv(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// Ouvre le sélecteur de fichier et lit le CSV choisi ; `null` si annulé.
Future<CsvFile?> pickCsvFile() async {
  const group = XTypeGroup(
    label: 'CSV',
    extensions: <String>['csv', 'txt'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  return CsvFile(name: file.name, content: decodeCsv(bytes));
}
