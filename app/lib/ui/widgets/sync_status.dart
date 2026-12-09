import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../platform/biometric_backend.dart';
import '../../sync/sync_format.dart';
import '../../sync/sync_service.dart';
import '../../sync/sync_state.dart';
import 'sync_reconnect_dialog.dart';

/// Bouton « synchroniser maintenant » de la topbar.
///
/// Synchronise dans les deux sens : tire un coffre serveur plus récent
/// (pull), puis pousse le local si le serveur n'a rien de plus récent
/// (push — y compris un push de sauvegarde resté en attente). Si le fichier
/// local est remplacé, [SyncService.onLocalReplaced] recharge le coffre
/// déverrouillé (voir `main.dart`). Masqué tant que la sync n'est pas
/// configurée avec une session active (la reconnexion passe par les réglages).
class SyncNowButton extends StatelessWidget {
  const SyncNowButton({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    if (!sync.isConfigured || !sync.isAuthenticated) {
      return const SizedBox.shrink();
    }
    // Capturé avant l'attente : le widget peut être détruit entre-temps
    // (un pull qui re-verrouille le coffre remplace toute la racine).
    final messenger = ScaffoldMessenger.of(context);
    return IconButton(
      tooltip: l10n.syncNow,
      icon: sync.isBusy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync),
      onPressed: sync.isBusy
          ? null
          : () async {
              final result = await sync.syncNow();
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    switch (result) {
                      SyncNowResult.pulled => l10n.syncPulledNewer,
                      SyncNowResult.pushed => l10n.syncPushedLocal,
                      SyncNowResult.upToDate => l10n.syncUpToDate,
                    },
                  ),
                ),
              );
            },
    );
  }
}

/// Indicateur compact de l'état de connexion au serveur de sync, pour la
/// topbar : un simple nuage coloré.
///
/// Quatre états :
/// - **Connecté** (nuage vert) : sync configurée, session active, sans erreur.
/// - **Hors ligne** (nuage orange) : configurée mais session expirée (à
///   reconnecter).
/// - **Hors ligne** (nuage rouge) : configurée mais erreur de connexion.
/// - **Hors ligne** (nuage gris) : sync non configurée.
///
/// L'indicateur est **toujours affiché** (y compris hors ligne) : le nuage
/// barré reste cliquable pour ouvrir la reconnexion, et le label montre
/// l'heure du **dernier sync** quand il en existe un (sinon « Hors ligne »).
///
/// Le survol (tooltip) donne le détail : l'adresse du serveur et la date du
/// dernier sync quand c'est connecté, l'erreur sinon.
///
/// Quand la session est absente ou expirée (sync configurée, pas de jeton),
/// l'indicateur est **cliquable** et ouvre le dialogue de reconnexion (mot de
/// passe, ou biométrie si elle est activée) : c'est le chemin le plus court
/// depuis le téléphone, sans passer par les réglages.
class SyncStatusIndicator extends StatelessWidget {
  const SyncStatusIndicator({super.key, this.biometric});

  /// Backend biométrique injectable (tests) : transmis au dialogue de
  /// reconnexion. `null` = backend de la plateforme, créé par le dialogue.
  final BiometricBackend? biometric;

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final localeTag = Localizations.localeOf(context).toString();

    // Session absente/expirée alors que la sync est configurée : l'indicateur
    // ouvre le dialogue de reconnexion. « Non configurée » (gris) n'a rien à
    // reconnecter, et une session active n'a pas à ouvrir de dialogue.
    final reconnectable = sync.isConfigured && !sync.isAuthenticated;

    final String label;
    final String tooltip;
    // État et couleurs partagés avec les réglages (voir `SyncState`).
    final state = sync.state;
    final color = state.color(scheme);
    final icon = state.icon;
    // Heure du dernier sync effectif (vide si jamais synchronisé) : affichée
    // aussi hors ligne — utile de savoir depuis quand le coffre est à jour.
    final lastCompact = formatSyncTimeCompact(sync.lastSyncAt, localeTag);
    switch (state) {
      case SyncState.connected:
        // Connecté (session active, sans erreur) : seule la date+heure du
        // dernier sync effectif est affichée (vide si aucun sync encore).
        label = lastCompact;
        final last = formatSyncTime(sync.lastSyncAt, localeTag);
        tooltip = last.isEmpty
            ? (sync.serverUrl ?? l10n.syncConnected)
            : '${sync.serverUrl ?? l10n.syncConnected}\n'
                '${l10n.syncLastSync} : $last';
      case SyncState.sessionExpired:
        // Configurée mais session expirée : à reconnecter (mot de passe).
        label = lastCompact.isEmpty ? l10n.syncOffline : lastCompact;
        tooltip = l10n.syncSessionExpired;
      case SyncState.serverError:
        // Erreur de connexion (configurée ou pas) : nuage barré rouge.
        label = lastCompact.isEmpty ? l10n.syncOffline : lastCompact;
        tooltip = sync.error ?? l10n.syncOffline;
      case SyncState.unconfigured:
        // Sync non configurée.
        label = lastCompact.isEmpty ? l10n.syncOffline : lastCompact;
        tooltip = l10n.syncStatusOff;
    }

    return Tooltip(
      message: tooltip,
      child: Builder(
        builder: (_) {
          final content = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: color),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: textTheme.labelSmall?.copyWith(color: color),
                  ),
                ],
              ],
            ),
          );
          // Session absente/expirée : un tap ouvre le dialogue de reconnexion.
          // Toute la zone (icône + label + marge tactile) est cliquable, pas
          // seulement le texte — sinon un tap sur le nuage ne fait rien.
          if (!reconnectable) return content;
          return InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => showSyncReconnectDialog(context, biometric: biometric),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: content,
            ),
          );
        },
      ),
    );
  }
}
