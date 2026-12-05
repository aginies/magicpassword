import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../sync/sync_client.dart';
import '../sync/sync_format.dart';
import '../sync/sync_service.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/empty_state.dart';

/// Écran « Vos appareils » : les sessions du compte de synchronisation, avec
/// renommage puis révocation une par une.
///
/// Sert à voir **où** le compte est connecté et à déconnecter un appareil
/// perdu/volé : la session révoquée est refusée par le serveur dès la requête
/// suivante (le jeton ne suffit plus). Comme plusieurs appareils partagent le
/// même nom de plateforme (« Android », « Linux »…), chaque session peut être
/// **renommée** (« Renommer ») pour la reconnaître avant de la révoquer. La
/// session appelante est marquée « Cet appareil » et ne se révoque pas
/// elle-même (« Se déconnecter » s'en charge) — mais se renomme.
///
/// Serveurs anciens (route inconnue → 404) : [SyncService.fetchSessions]
/// renvoie `null` et l'écran affiche un message dédié au lieu d'une erreur.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  /// `null` = chargement en cours ; liste = sessions du compte.
  List<SessionInfo>? _sessions;

  /// Le serveur ne connaît pas la route (404 : version ancienne).
  bool _unsupported = false;

  /// Message d'erreur (réseau, session) — affiché tel quel.
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _sessions = null;
      _unsupported = false;
      _error = null;
    });
    try {
      final sessions = await context.read<SyncService>().fetchSessions();
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _unsupported = sessions == null;
      });
    } on SyncException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  /// Demande un nom personnalisé puis renomme la session côté serveur
  /// (`PUT /api/sessions/{id}`). Un `false` (404 : session déjà révoquée ou
  /// serveur ancien) est signalé sans crash ; la liste est rechargée dans
  /// tous les cas pour refléter l'état réel.
  Future<void> _rename(SessionInfo session) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final messenger = ScaffoldMessenger.of(context);
    final controller = TextEditingController(text: session.label);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deviceRename),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: l10n.deviceRenameHint),
          onChanged: (_) => UserActivity.ping(),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.deviceRename),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final renamed =
          await sync.renameSession(session.id, controller.text.trim());
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(renamed ? l10n.deviceRenamed : l10n.deviceAlreadyRevoked),
      ));
      await _load();
    } on SyncException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _revoke(SessionInfo session) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.deviceRevoke,
      content: Text(l10n.deviceRevokeConfirm(
        session.label.isEmpty ? l10n.deviceUnknown : session.label,
      )),
      confirmLabel: l10n.deviceRevoke,
      destructive: true,
    );
    if (!confirmed) return;
    try {
      final revoked = await sync.revokeSession(session.id);
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(revoked ? l10n.deviceRevoked : l10n.deviceAlreadyRevoked),
      ));
      await _load();
    } on SyncException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final localeTag = Localizations.localeOf(context).toString();
    final sessions = _sessions;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.yourDevices),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: l10n.retry,
            onPressed: _load,
          ),
        ],
      ),
      body: switch (true) {
        _ when _error != null => EmptyState(
            icon: Icons.cloud_off,
            title: l10n.yourDevices,
            hint: _error!,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ when _unsupported => EmptyState(
            icon: Icons.devices_other,
            title: l10n.devicesUnsupported,
            hint: l10n.yourDevicesHint,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ when sessions == null =>
          const Center(child: CircularProgressIndicator()),
        _ when sessions.isEmpty => EmptyState(
            icon: Icons.devices_other,
            title: l10n.yourDevices,
            hint: l10n.yourDevicesHint,
            titleTextStyle: Theme.of(context).textTheme.bodyLarge,
          ),
        _ => ListView.separated(
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: sessions.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final s = sessions[i];
              return _DeviceTile(
                session: s,
                createdLabel:
                    formatSyncTimeCompact(s.createdAt, localeTag),
                onRename: () => _rename(s),
                onRevoke: s.current ? null : () => _revoke(s),
              );
            },
          ),
      },
    );
  }
}

/// Ligne d'un appareil : nom (ou repli), date de connexion, bouton « Renommer
/// » (toujours disponible, y compris pour soi), puis badge « Cet appareil »
/// ou bouton « Révoquer ».
class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.session,
    required this.createdLabel,
    required this.onRename,
    required this.onRevoke,
  });

  final SessionInfo session;
  final String createdLabel;

  /// Ouvre le dialogue de renommage (nom personnalisé pour reconnaître
  /// l'appareil avant de le révoquer).
  final VoidCallback onRename;

  /// `null` pour la session courante (pas de révocation de soi-même).
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(
        session.current ? Icons.smartphone : Icons.computer,
        color: scheme.outline,
      ),
      title: Text(session.label.isEmpty ? l10n.deviceUnknown : session.label),
      subtitle: Text(
        session.current
            ? '${l10n.deviceCurrent} · $createdLabel'
            : createdLabel,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: l10n.deviceRename,
            onPressed: onRename,
          ),
          if (onRevoke != null)
            TextButton(
              onPressed: onRevoke,
              child: Text(l10n.deviceRevoke),
            )
          else
            Chip(
              label: Text(l10n.deviceCurrent),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}