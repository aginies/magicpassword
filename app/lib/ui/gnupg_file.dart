import 'package:file_selector/file_selector.dart';

import 'csv_import.dart' show decodeCsv;

/// Contenu d'un fichier de clé GnuPG choisi par l'utilisateur.
class GnupgFile {
  const GnupgFile({required this.name, required this.content});

  /// Nom du fichier (affiché dans les messages).
  final String name;

  /// Contenu texte décodé (armure ASCII ; le vrai filtre est le sniffage du
  /// contenu, l'extension n'engage à rien — voir `GnuPGArmor.parse`).
  final String content;
}

/// Ouvre le sélecteur de fichier et lit la clé GnuPG choisie ; `null` si
/// annulé. Même plomberie que [pickCsvFile] (voir `csv_import.dart`).
///
/// L'extension ne préjuge de rien : `gpg --output` écrit n'importe quel nom,
/// et le contenu est de toute façon validé bloc par bloc par `GnuPGArmor`.
Future<GnupgFile?> pickGnupgFile() async {
  const group = XTypeGroup(
    label: 'Clés GnuPG',
    extensions: <String>['asc', 'key', 'sec', 'pgp', 'gpg', 'txt'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  return GnupgFile(name: file.name, content: decodeCsv(bytes));
}