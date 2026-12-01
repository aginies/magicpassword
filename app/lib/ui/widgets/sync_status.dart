import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../sync/sync_format.dart';
import '../../sync/sync_service.dart';

/// Bouton « synchroniser maintenant » de la topbar.
///
/// Tire un coffre serveur plus récent (pull) ; si le fichier local est
/// remplacé, [SyncService.onLocalReplaced] recharge le coffre déverrouillé
/// (voir `main.dart`). Masqué tant que la sync n'est pas configurée avec une
/// session active (la reconnexion passe par les réglages).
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
              final replaced = await sync.pullNow();
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    replaced ? l10n.syncPulledNewer : l10n.syncUpToDate,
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
/// Le survol (tooltip) donne le détail : l'adresse du serveur et la date du
/// dernier sync quand c'est connecté, l'erreur sinon.
class SyncStatusIndicator extends StatelessWidget {
  const SyncStatusIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final localeTag = Localizations.localeOf(context).toString();

    final Color color;
    final IconData icon;
    final String label;
    final String tooltip;
    if (sync.isConfigured && sync.isAuthenticated && sync.error == null) {
      // Connecté (session active, sans erreur) : seule la date+heure du
      // dernier sync effectif est affichée (vide si aucun sync encore).
      color = Colors.green;
      icon = Icons.cloud_done;
      label = formatSyncTimeCompact(sync.lastSyncAt, localeTag);
      final last = formatSyncTime(sync.lastSyncAt, localeTag);
      tooltip = last.isEmpty
          ? (sync.serverUrl ?? l10n.syncConnected)
          : '${sync.serverUrl ?? l10n.syncConnected}\n'
              '${l10n.syncLastSync} : $last';
    } else if (sync.isConfigured && !sync.isAuthenticated) {
      // Configurée mais session expirée : à reconnecter (mot de passe).
      color = Colors.orange;
      icon = Icons.cloud_off;
      label = l10n.syncOffline;
      tooltip = l10n.syncSessionExpired;
    } else if (sync.isConfigured) {
      // Configurée mais injoignable (erreur de connexion).
      color = scheme.error;
      icon = Icons.cloud_off;
      label = l10n.syncOffline;
      tooltip = sync.error ?? l10n.syncOffline;
    } else {
      // Sync non configurée.
      color = scheme.onSurfaceVariant;
      icon = Icons.cloud_off;
      label = l10n.syncOffline;
      tooltip = l10n.syncStatusOff;
    }

    return Tooltip(
      message: tooltip,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: color),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(label, style: textTheme.labelSmall?.copyWith(color: color)),
            ],
          ],
        ),
      ),
    );
  }
}
