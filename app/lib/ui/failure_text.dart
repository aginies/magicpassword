import '../l10n/app_localizations.dart';
import '../state/failure.dart';

/// **Le seul** formateur d'échecs utilisateur : traduit une [Failure] en
/// phrase, dans la langue active.
///
/// Les contrôleurs ne connaissent ni la langue ni les ARB (voir
/// `state/failure.dart`) : cette fonction est le seul endroit où un échec
/// devient une phrase. Elle remplace les deux formateurs parallèles
/// (`vaultErrorText` et `groupErrorText`) : même gabarit, même règle pour le
/// détail — [Failure.detail] (message brut d'exception ou de serveur, jamais
/// traduit) est ajouté entre parenthèses via `vaultErrorWithDetail` quand il
/// existe : la phrase traduite reste la réponse principale, le détail sert au
/// diagnostic.
String failureText(AppLocalizations l10n, Failure failure) {
  final message = switch (failure.kind) {
    // --- coffre personnel ---
    FailureKind.vaultMissing => l10n.vaultErrorMissing,
    FailureKind.vaultWrongPassword => l10n.vaultErrorWrongPassword,
    FailureKind.vaultCorrupt => l10n.vaultErrorCorrupt,
    FailureKind.vaultCreateFailed => l10n.vaultErrorCreateFailed,
    FailureKind.vaultOpenFailed => l10n.vaultErrorOpenFailed,
    FailureKind.vaultSaveFailed => l10n.vaultErrorSaveFailed,
    FailureKind.vaultChangePasswordFailed =>
      l10n.vaultErrorChangePasswordFailed,
    // --- groupes de partage ---
    FailureKind.groupNotConnected => l10n.groupErrNotConnected,
    FailureKind.groupInvalidCode => l10n.groupCodeInvalid,
    FailureKind.groupNotMember => l10n.groupErrNotMember,
    FailureKind.groupKeyMissing => l10n.groupNoKey,
    FailureKind.groupKeyStale => l10n.groupKeyRotated,
    FailureKind.groupNoBlob => l10n.groupErrNoBlob,
    FailureKind.groupConflict => l10n.groupConflictReloaded,
    FailureKind.groupWrongKey => l10n.groupErrWrongKey,
    FailureKind.groupNetwork => l10n.groupErrNetwork,
    FailureKind.groupServer => l10n.groupErrServer,
    FailureKind.groupOffline => l10n.groupErrOffline,
    FailureKind.groupNoCache => l10n.groupErrNoCache,
  };
  if (failure.detail.isEmpty) return message;
  return l10n.vaultErrorWithDetail(message, failure.detail);
}