import '../l10n/app_localizations.dart';
import '../state/vault_error.dart';

/// Traduit une [VaultError] pour l'affichage.
///
/// Le contrôleur ne connaît ni la langue ni les ARB (voir `state/vault_error.dart`) :
/// cette fonction est le seul endroit où une erreur du coffre devient une
/// phrase, dans la langue active.
///
/// [VaultError.detail] (message brut d'exception) est ajouté entre parenthèses
/// quand il existe : la phrase traduite reste la réponse principale, le détail
/// sert au diagnostic.
String vaultErrorText(AppLocalizations l10n, VaultError error) {
  final message = switch (error.kind) {
    VaultErrorKind.missing => l10n.vaultErrorMissing,
    VaultErrorKind.wrongPassword => l10n.vaultErrorWrongPassword,
    VaultErrorKind.corrupt => l10n.vaultErrorCorrupt,
    VaultErrorKind.createFailed => l10n.vaultErrorCreateFailed,
    VaultErrorKind.openFailed => l10n.vaultErrorOpenFailed,
    VaultErrorKind.saveFailed => l10n.vaultErrorSaveFailed,
    VaultErrorKind.changePasswordFailed => l10n.vaultErrorChangePasswordFailed,
  };
  final detail = error.detail;
  if (detail == null || detail.isEmpty) return message;
  return l10n.vaultErrorWithDetail(message, detail);
}
