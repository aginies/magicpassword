/// Erreurs du coffre, **indépendantes de la langue**.
///
/// Le contrôleur ne fabrique aucune phrase : il décrit le fait
/// ([VaultErrorKind]) et garde le message brut de l'exception ([detail])
/// comme complément de diagnostic. La traduction se fait dans l'UI, avec les
/// ARB (`l10n`), au moment de l'affichage — voir `ui/vault_error_text.dart`.
///
/// Sans ça, les messages étaient écrits en français dans le contrôleur : un
/// utilisateur anglophone ou germanophone recevait du français, et les tests
/// ne pouvaient pas vérifier autre chose qu'une chaîne de caractères.
library;

/// Nature d'une erreur du coffre.
enum VaultErrorKind {
  /// Aucun fichier de coffre à l'emplacement attendu.
  missing,

  /// Mot de passe maître refusé par le fichier.
  wrongPassword,

  /// Fichier présent mais illisible (en-tête, HMAC, déchiffrement).
  corrupt,

  /// La création du coffre a échoué (écriture disque, KDF…).
  createFailed,

  /// L'ouverture a échoué pour une autre raison que ci-dessus.
  openFailed,

  /// La sauvegarde a échoué (disque plein, permissions…).
  saveFailed,

  /// Le changement de mot de passe maître a échoué.
  changePasswordFailed,
}

/// Erreur du coffre : une nature + un détail technique optionnel (message
/// d'exception, jamais traduit).
class VaultError {
  const VaultError(this.kind, {this.detail});

  final VaultErrorKind kind;

  /// Message brut de l'exception sous-jacente, s'il y en a un. Affiché entre
  /// parenthèses, après la phrase traduite : utile au diagnostic, jamais
  /// présenté comme le message principal.
  final String? detail;

  @override
  String toString() => detail == null ? '$kind' : '$kind: $detail';
}
