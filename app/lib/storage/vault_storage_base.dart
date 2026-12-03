import 'dart:typed_data';

/// Accès au coffre (blob chiffré, enveloppe MPQ1) indépendant de la plateforme.
///
/// Le coffre est **toujours chiffré** au repos : ce qui est écrit ici n'est que
/// des octets chiffrés. Deux implémentations, choisies à la compilation par
/// `vault_storage.dart` :
/// - desktop / mobile : un fichier sur disque (`dart:io`) ;
/// - web : `localStorage` (pas d'accès fichier dans le navigateur).
///
/// L'API est volontairement **synchrone en lecture** (`exists` / `readBytes`) :
/// le contrôleur et le service de synchro lisent le blob de façon synchrone
/// aujourd'hui, et `localStorage` l'est aussi — pas besoin de rendre ces
/// chemins asynchrones.
abstract class VaultStorage {
  /// Prépare le stockage (résolution du répertoire docs sur desktop/mobile ;
  /// no-op sur le web). À appeler dans `main()` avant de créer le contrôleur.
  Future<void> init();

  /// Chemin (identifiant) par défaut du coffre.
  String get defaultVaultPath;

  /// Vrai si un coffre existe à [path].
  bool exists(String path);

  /// Lit les octets du coffre. Lève si absent.
  Uint8List readBytes(String path);

  /// Écrit le coffre (crée le répertoire parent si nécessaire sur disque).
  Future<void> writeBytes(String path, Uint8List bytes);

  /// Supprime le coffre (no-op s'il est déjà absent).
  Future<void> delete(String path);
}
