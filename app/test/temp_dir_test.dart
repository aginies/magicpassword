import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// `deleteTempDir()` — nettoyage de fin de test tolérant aux E/S encore en vol.
///
/// Le cas qui a motivé ce helper (fichier verrouillé par un descripteur ouvert)
/// n'est pas reproductible sur POSIX : y supprimer un fichier ouvert réussit
/// toujours. Ces tests couvrent donc le contrat utile ici — il nettoie, et il
/// ne lève jamais quand le répertoire est déjà parti.
void main() {
  test('supprime un répertoire et son contenu', () async {
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir');
    final file = File(p.join(dir.path, 'vault.mpvault'));
    await file.writeAsBytes(const [1, 2, 3], flush: true);

    await deleteTempDir(dir);

    expect(dir.existsSync(), isFalse);
  });

  test('ne lève pas si le répertoire a déjà disparu', () async {
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir-gone');
    await dir.delete(recursive: true);

    await expectLater(deleteTempDir(dir), completes);
  });

  test('abandonne sans lever quand le répertoire reste verrouillé', () async {
    // Windows n'a pas chmod ; sur POSIX retirer le droit d'écriture du dossier
    // rend ses entrées insupprimables (EACCES) — l'équivalent d'un descripteur
    // encore ouvert sous Windows.
    if (Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir-locked');
    await File(p.join(dir.path, 'vault.mpvault')).writeAsBytes(const [1]);
    await Process.run('chmod', ['0555', dir.path]);

    try {
      // Le contrat qui garde la CI verte : au pire un répertoire qui traîne
      // dans %TEMP%, jamais un test en échec pour un détail de nettoyage.
      await expectLater(deleteTempDir(dir), completes);
      expect(dir.existsSync(), isTrue, reason: 'verrou toujours en place');
    } finally {
      await Process.run('chmod', ['0755', dir.path]);
      await dir.delete(recursive: true);
    }
  });
}
