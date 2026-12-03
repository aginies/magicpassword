import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Supprime le répertoire temporaire d'un test, au mieux.
///
/// Plusieurs tests d'écran déclenchent une **vraie** sauvegarde du coffre
/// (`File.writeAsBytes`) depuis un `tap`, sans l'attendre : les assertions ne
/// portent que sur l'état mémoire. Le test se termine donc avec une écriture
/// en vol, et sur Windows le descripteur encore ouvert verrouille le fichier :
/// `Directory.delete` échoue sur `PathAccessException` (errno 32) — ce qui
/// faisait échouer le job CI `app (Windows)` sur trois tests pourtant verts.
/// Sous Linux/macOS, supprimer un fichier encore ouvert réussit (l'inode survit
/// jusqu'à la fermeture), d'où l'écart entre les deux plateformes.
///
/// Attendre ne suffit pas toujours : la complétion d'une E/S démarrée dans la
/// zone factice de `testWidgets` est une microtâche que plus aucun `pump` ne
/// vide après la fin du test. D'où la stratégie : quelques reprises (l'écriture
/// se termine souvent pendant le `tearDown`), puis abandon du nettoyage avec un
/// avertissement. Un répertoire de quelques kilo-octets resté dans `%TEMP%`
/// coûte moins qu'un test vert qui échoue sur un détail de plomberie.
Future<void> deleteTempDir(Directory dir) async {
  const pause = Duration(milliseconds: 25);
  const attempts = 20; // ≈ 0,5 s

  // Un test qui échoue dans son `setUp` n'a pas créé le répertoire.
  if (!await dir.exists()) return;

  for (var attempt = 1;; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException catch (e) {
      if (attempt >= attempts) {
        printOnFailure(
          'répertoire temporaire non supprimé (${dir.path}) : ${e.message}',
        );
        return;
      }
      await Future<void>.delayed(pause);
    }
  }
}
