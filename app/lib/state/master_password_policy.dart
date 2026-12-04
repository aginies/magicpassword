/// Politique du mot de passe maître, côté **création** du coffre.
///
/// Le coffre est chiffré en local : le serveur ne voit jamais ce mot de passe.
/// La règle locale est donc la seule qui existe pour lui — même seuil que le
/// mot de passe de compte (`server/lib/src/server.dart`, 8 caractères), et
/// [StrengthMeter] (`core/lib/vault/strength.dart`) pour conseiller au-delà.
library;

/// Longueur minimale du mot de passe maître à la **création** d'un coffre.
const int kMinMasterPasswordLength = 8;

/// Raison du refus d'un mot de passe maître saisi à la création.
enum MasterPasswordIssue {
  /// Rien de saisi.
  empty,

  /// Plus court que [kMinMasterPasswordLength].
  tooShort,
}

/// Contrôle la saisie à la création d'un coffre : `null` = accepté.
///
/// Volontairement **pas** appliqué au déverrouillage : un coffre créé avant
/// l'introduction de cette règle doit rester ouvrable, sinon l'application
/// s'enfermerait dehors. L'écran de déverrouillage se contente du mètre de
/// robustesse.
MasterPasswordIssue? checkMasterPassword(String? value) {
  if (value == null || value.isEmpty) return MasterPasswordIssue.empty;
  if (value.length < kMinMasterPasswordLength) {
    return MasterPasswordIssue.tooShort;
  }
  return null;
}
