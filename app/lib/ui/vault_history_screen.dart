import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_client.dart';
import '../sync/sync_format.dart';
import '../sync/sync_service.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/empty_state.dart';

/// Écran « Historique du coffre » : les versions serveur conservées
/// (append-only, côté serveur) avec restauration une par une.
///
/// La restauration remplace le coffre courant **côté serveur** (timestamp
/// monotone réassigné) ; le local est tiré immédiatement après, et les autres
/// appareils la prennent au prochain sync. D'où la confirmation « destructive »
/// avant chaque restauration.
///
/// Serveurs anciens (route inconnue → 404) : [SyncService.fetchVaultHistory]
/// renvoie `null` et l'écran affiche un message dédié au lieu d'une erreur.
class VaultHistoryScreen extends StatefulWidget {
  const VaultHistoryScreen({super.key});

  @override
  State<VaultHistoryScreen> createState() => _VaultHistoryScreenState();
}

class _VaultHistoryScreenState extends State<VaultHistoryScreen> {
  /// `null` = chargement en cours ; liste vide = rien de stocké.
  List<VaultHistoryEntry>? _entries;

  /// Le serveur ne connaît pas la route (404 : version ancienne).
  bool _unsupported = false;

  /// Message d'erreur (réseau, session) — affiché tel quel.
  String? _error;

  /// Restauration en cours (voile plein écran via [SyncService.isBusy]).
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _entries = null;
      _unsupported = false;
      _error = null;
    });
    try {
      final entries = await context.read<SyncService>().fetchVaultHistory();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _unsupported = entries == null;
      });
    } on SyncException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  Future<void> _restore(VaultHistoryEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.vaultHistoryRestore,
      content: Text(l10n.vaultHistoryRestoreConfirm(entry.version)),
      confirmLabel: l10n.vaultHistoryRestore,
      destructive: true,
    );
    if (!confirmed) return;
    setState(() => _busy = true);
    try {
      final restored = await sync.restoreVaultVersion(entry.id);
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(restored
            ? l10n.vaultHistoryRestored
            : l10n.vaultHistoryRestoreFailed),
      ));
      if (restored) await _load();
    } on SyncException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final localeTag = Localizations.localeOf(context).toString();
    final entries = _entries;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.vaultHistory),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: l10n.retry,
            onPressed: _busy ? null : _load,
          ),
        ],
      ),
      body: switch (true) {
        _ when _error != null => EmptyState(
            icon: Icons.cloud_off,
            title: l10n.vaultHistory,
            hint: _error!,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ when _unsupported => EmptyState(
            icon: Icons.history_toggle_off,
            title: l10n.vaultHistoryUnsupported,
            hint: l10n.vaultHistoryHint,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ when entries == null =>
          const Center(child: CircularProgressIndicator()),
        _ when entries.isEmpty => EmptyState(
            icon: Icons.history,
            title: l10n.vaultHistoryEmpty,
            hint: l10n.vaultHistoryHint,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ => ListView.separated(
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: entries.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) =>
                _HistoryTile(
                  entry: entries[i],
                  dateLabel: formatSyncTime(entries[i].timestamp, localeTag),
                  onRestore: () => _restore(entries[i]),
                ),
          ),
      },
    );
  }
}

/// Ligne d'une version : date, numéro, taille, et le bouton « Restaurer ».
class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.dateLabel,
    required this.onRestore,
  });

  final VaultHistoryEntry entry;
  final String dateLabel;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final sizeKb = (entry.size / 1024).toStringAsFixed(1);
    return ListTile(
      leading: Icon(Icons.history, color: scheme.outline),
      title: Text('#${entry.version}'),
      subtitle: Text('$dateLabel · $sizeKb Ko · ${entry.checksum.substring(0, 8)}'),
      trailing: FilledButton.tonal(
        onPressed: onRestore,
        child: Text(l10n.vaultHistoryRestore),
      ),
    );
  }
}