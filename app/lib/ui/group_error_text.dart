import '../l10n/app_localizations.dart';
import '../state/group_controller.dart';

/// Traduit un [GroupException] en phrase affichable.
///
/// Comme `vaultErrorText`, la traduction vit dans l'UI : le contrôleur ne
/// connaît que le [GroupErrorKind], jamais les ARB.
String groupErrorText(AppLocalizations l10n, GroupException error) {
  return switch (error.kind) {
    GroupErrorKind.notConnected => l10n.groupErrNotConnected,
    GroupErrorKind.invalidCode => l10n.groupCodeInvalid,
    GroupErrorKind.notMember => l10n.groupErrNotMember,
    GroupErrorKind.keyMissing => l10n.groupNoKey,
    GroupErrorKind.keyStale => l10n.groupKeyRotated,
    GroupErrorKind.noBlob => l10n.groupErrNoBlob,
    GroupErrorKind.conflict => l10n.groupConflictReloaded,
    GroupErrorKind.wrongKey => l10n.groupErrWrongKey,
    GroupErrorKind.network => l10n.groupErrNetwork,
    GroupErrorKind.server => l10n.groupErrServer,
  };
}
