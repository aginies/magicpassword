import 'package:material_ui/material_ui.dart';

/// État de connexion au serveur de sync, dérivé de [SyncService]
/// (`configured` / `authenticated` / `error`).
///
/// Source unique de vérité partagée entre l'indicateur de la topbar
/// (`SyncStatusIndicator`) et la pastille de statut des réglages : ils
/// doivent décrire le même état avec les mêmes couleurs.
enum SyncState {
  /// Session active, sans erreur.
  connected,

  /// Configurée mais session absente/expirée : à reconnecter.
  sessionExpired,

  /// Erreur de connexion récente (serveur injoignable, réseau), configurée
  /// ou non.
  serverError,

  /// Sync jamais configurée, sans erreur.
  unconfigured;

  /// Dérive l'état des trois signaux bruts. Ordre volontaire : une session
  /// expirée prime sur une erreur (l'action utile est « se reconnecter »),
  /// et l'erreur prime sur « jamais configurée » (un échec récent doit être
  /// visible même sans compte).
  static SyncState of({
    required bool configured,
    required bool authenticated,
    required bool hasError,
  }) {
    if (configured && authenticated && !hasError) return SyncState.connected;
    if (configured && !authenticated) return SyncState.sessionExpired;
    if (hasError) return SyncState.serverError;
    return SyncState.unconfigured;
  }
}

/// Couleur et icône associées à chaque état — le « nuage » de sync a les
/// mêmes couleurs partout dans l'app.
extension SyncStateAppearance on SyncState {
  Color color(ColorScheme scheme) => switch (this) {
    SyncState.connected => Colors.green,
    SyncState.sessionExpired => Colors.orange,
    SyncState.serverError => scheme.error,
    SyncState.unconfigured => scheme.onSurfaceVariant,
  };

  IconData get icon => switch (this) {
    SyncState.connected => Icons.cloud_done,
    SyncState.sessionExpired ||
    SyncState.serverError ||
    SyncState.unconfigured =>
      Icons.cloud_off,
  };
}