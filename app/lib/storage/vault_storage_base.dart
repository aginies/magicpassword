import 'dart:typed_data';

/// Accès au coffre (blob chiffré, enveloppe MPQ1) indépendant de la plateforme.
///
/// Le coffre est **toujours chiffré** au repos : ce qui est écrit ici n'est que
/// des octets chiffrés. L'implémentation est choisie dans `vault_storage.dart`
/// (fichier sur disque, `dart:io`).
///
/// L'API est volontairement **synchrone en lecture** (`exists` / `readBytes`) :
/// le cas échéant la synchro et le contrôleur lisent le blob de façon synchrone ;
/// seules les écritures sont asynchrones.
abstract class VaultStorage {
  /// Prépare le stockage : résout le répertoire du coffre et migre un coffre
  /// resté à l'ancien emplacement. À appeler dans `main()` avant de créer le
  /// contrôleur.
  ///
  /// [vaultPath] impose un emplacement précis au coffre (argument `--vault`
  /// ou variable `MAGICPASSWORD_VAULT`) : le répertoire parent est créé et la
  /// migration héritée est ignorée — l'utilisateur a choisi où vit son coffre.
  Future<void> init({String? vaultPath});

  /// Chemin (identifiant) par défaut du coffre.
  String get defaultVaultPath;

  /// Vrai si un coffre existe à [path].
  bool exists(String path);

  /// Lit les octets du coffre. Lève si absent.
  Uint8List readBytes(String path);

  /// Écrit le coffre (crée le répertoire parent si nécessaire sur disque).
  ///
  /// L'écriture est **atomique** (fichier temporaire + renommage) : un crash
  /// en cours d'écriture ne tronque jamais le coffre existant. Sur disque,
  /// une sauvegarde locale est ensuite conservée à côté du coffre (best-
  /// effort — voir `vault_storage_io.dart`).
  Future<void> writeBytes(String path, Uint8List bytes);

  /// Supprime le coffre, et avec lui ses sauvegardes locales (no-op s'il est
  /// déjà absent).
  Future<void> delete(String path);
}
