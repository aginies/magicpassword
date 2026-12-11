import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../platform/biometric_backend.dart';
import '../platform/biometric_factory.dart';
import '../state/group_controller.dart';
import '../state/settings.dart';
import '../state/vault_controller.dart';
import '../sync/sync_client.dart' show SyncException, isAllowedServerUrl;
import '../sync/sync_format.dart';
import '../sync/sync_service.dart';
import '../sync/sync_state.dart';
import 'csv_export.dart';
import 'devices_screen.dart';
import 'import_screen.dart';
import 'kdbx_file.dart';
import 'kdbx_import_screen.dart';
import 'trash_screen.dart';
import 'vault_history_screen.dart';
import 'exception_text.dart';
import 'failure_text.dart';
import 'widgets/busy_button.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/dialog_error_text.dart';
import 'widgets/sync_reconnect_dialog.dart';

/// Écran de réglages : apparence (thème, langue), sécurité (biométrie,
/// auto-lock), synchronisation, données, import/export.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.biometric});

  /// Backend biométrique injectable (tests). `null` = backend de la
  /// plateforme, créé à l'ouverture de l'écran.
  final BiometricBackend? biometric;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  BiometricAvailability _biometricAvailability =
      BiometricAvailability.unavailable;

  /// Backend biométrique de la plateforme (fprintd sur Linux, local_auth
  /// ailleurs) — utilisé pour la vérification de disponibilité.
  late final BiometricBackend _biometric;

  /// Stockage du mot de passe maître pour le déblocage biométrique (même
  /// clé et même stockage que l'écran de déblocage).
  static const _storage = FlutterSecureStorage();

  @override
  void initState() {
    super.initState();
    _biometric = widget.biometric ?? createBiometricBackend();
    _checkBiometric();
  }

  Future<void> _checkBiometric() async {
    final availability = await _biometric.availability();
    if (mounted) setState(() => _biometricAvailability = availability);
  }

  /// Sous-titre de l'interrupteur biométrique.
  String _biometricSubtitle(AppLocalizations l10n) {
    return switch (_biometricAvailability) {
      BiometricAvailability.ready => l10n.biometricHint,
      BiometricAvailability.notEnrolled => l10n.fprintNotEnrolled,
      BiometricAvailability.unavailable => l10n.biometricUnavailable,
    };
  }

  List<Widget> _buildSyncTiles(BuildContext context) {
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    final localeTag = Localizations.localeOf(context).toString();
    if (!sync.isConfigured) {
      return [
        ListTile(
          leading: const Icon(Icons.cloud_upload_outlined),
          title: Text(l10n.syncConnect),
          subtitle: Text(l10n.syncConnectHint),
          onTap: () => _showConnectDialog(context),
        ),
      ];
    }
    // Dernière synchronisation (date + heure), si connue.
    final lastSync = formatSyncTime(sync.lastSyncAt, localeTag);
    // « Connecté » au sens des réglages = session active (avec ou sans
    // erreur de sync passagère) — exactement l'ancien test `isAuthenticated`,
    // exprimé via la machine d'états partagée (voir `SyncState`).
    final hasSession =
        sync.state == SyncState.connected ||
        sync.state == SyncState.serverError;
    return [
      ListTile(
        leading: const Icon(Icons.cloud_outlined),
        title: Text(l10n.syncServerAddress),
        subtitle: Text(sync.serverUrl ?? ''),
        // Statut de connexion en fin de ligne (connecté / session expirée) :
        // le titre est l'adresse du serveur, pas le statut. La case
        // « Se reconnecter » (ci-dessous) prend le relais si la session a
        // expiré. État dérivé de la machine partagée (voir `SyncState`,
        // également utilisée par l'indicateur de topbar) : ici le rendu
        // reste binaire — session active (même avec une erreur de sync
        // passagère) = vert, session expirée = orange.
        trailing: Icon(
          hasSession ? Icons.cloud_done : Icons.cloud_off,
          color: hasSession ? Colors.green : Colors.orange,
          size: 22,
        ),
      ),
      // Changement du mot de passe du compte : juste sous l'adresse (c'est
      // l'identifiant du compte, pas le mot de passe maître du coffre).
      // Exige une session active (le serveur vérifie le mot de passe courant).
      if (sync.isAuthenticated)
        ListTile(
          leading: const Icon(Icons.key_outlined),
          title: Text(l10n.syncChangePassword),
          subtitle: Text(l10n.syncChangePasswordHint),
          enabled: !sync.isBusy,
          onTap: () => _showChangeSyncPasswordDialog(context),
        ),
      // Reconnexion par biométrie : mémorise le mot de passe du compte dans le
      // keystore pour renouveler la session par empreinte / Face ID. Masquée
      // quand aucun matériel biométrique n'est utilisable (le réglage ne
      // servirait à rien).
      if (sync.isConfigured &&
          _biometricAvailability != BiometricAvailability.unavailable)
        SwitchListTile(
          secondary: const Icon(Icons.fingerprint),
          title: Text(l10n.syncBiometric),
          subtitle: Text(l10n.syncBiometricHint),
          value: sync.biometricReconnect,
          onChanged: (v) => _setSyncBiometric(context, v),
        ),
      if (lastSync.isNotEmpty)
        ListTile(
          leading: const Icon(Icons.access_time),
          title: Text(l10n.syncLastSync),
          subtitle: Text(lastSync),
        ),
      // Synchro automatique : on/off + intervalle (1/2/5/10 min). Ne s'exécute
      // que si le coffre est déverrouillé — pas de sync sur l'écran de
      // déblocage (il faut saisir le mot de passe maître).
      SwitchListTile(
        secondary: const Icon(Icons.autorenew),
        title: Text(l10n.syncAuto),
        subtitle: Text(
          sync.autoSyncEnabled
              ? l10n.minutes(sync.autoSyncIntervalMinutes)
              : l10n.syncStatusOff,
        ),
        value: sync.autoSyncEnabled,
        onChanged: (v) => sync.setAutoSync(v, sync.autoSyncIntervalMinutes),
      ),
      if (sync.autoSyncEnabled)
        ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: Text(l10n.syncAutoInterval),
          trailing: DropdownButton<int>(
            value: sync.autoSyncIntervalMinutes,
            onChanged: (v) {
              if (v != null) sync.setAutoSync(true, v);
            },
            items: [
              for (final m in SyncService.autoSyncIntervalOptions)
                DropdownMenuItem(
                  value: m,
                  child: Text(l10n.minutes(m)),
                ),
            ],
          ),
        ),
      if (sync.error != null)
        ListTile(
          leading: const Icon(Icons.error_outline, color: Colors.red),
          title: Text(sync.error!),
        ),
      if (sync.serverHasNewer)
        ListTile(
          leading: const Icon(Icons.warning_amber, color: Colors.orange),
          title: Text(l10n.syncServerNewer),
          onTap: () => sync.pullNow(),
        ),
      if (sync.isAuthenticated) ...[
        ListTile(
          leading: sync.isBusy
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.sync),
          title: Text(l10n.syncNow),
          enabled: !sync.isBusy,
          onTap: () => sync.syncNow(),
        ),
        ListTile(
          leading: const Icon(Icons.person_remove, color: Colors.red),
          title: Text(l10n.syncDeleteAccount),
          subtitle: Text(l10n.syncDeleteAccountHint),
          onTap: () => _showDeleteAccountDialog(context),
        ),
      ] else
        ListTile(
          leading: const Icon(Icons.login),
          title: Text(l10n.syncReconnect),
          subtitle: Text(l10n.syncReconnectHint),
          enabled: !sync.isBusy,
          onTap: () => _showReconnectDialog(context),
        ),
      ListTile(
        leading: const Icon(Icons.link_off),
        title: Text(l10n.syncDisconnect),
        onTap: () async {
          // La déconnexion serveur reste en fire-and-forget (comme avant) :
          // un serveur lent ne doit pas retarder l'effacement local.
          unawaited(sync.disconnect());
          // Attendu : l'effacement du cache des groupes (et des clés du
          // keystore) doit être terminé avant tout arrêt du processus.
          await context.read<GroupController>().clear();
        },
      ),
    ];
  }

  /// Active / désactive la reconnexion par biométrie au serveur.
  ///
  /// À l'activation, le mot de passe du compte n'est pas en mémoire (il n'est
  /// jamais conservé) : on le demande **une fois** pour l'enregistrer dans le
  /// keystore, sinon la biométrie n'aurait aucun secret à débloquer. À la
  /// désactivation (ou en cas d'annulation), rien n'est conservé.
  Future<void> _setSyncBiometric(BuildContext context, bool value) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final messenger = ScaffoldMessenger.of(context);
    if (!value) {
      sync.biometricReconnect = false;
      await sync.forgetStoredPassword();
      return;
    }
    sync.biometricReconnect = true;
    if (await sync.hasStoredPassword || !context.mounted) return;
    final password = await _askAccountPassword(context);
    if (password == null) {
      // Annulé : sans secret mémorisé, le réglage ne servirait à rien.
      sync.biometricReconnect = false;
      return;
    }
    try {
      await sync.rememberPassword(password);
    } on Exception {
      // Keystore indisponible (verrouillé, absent) : on ne laisse pas croire
      // que la biométrie fonctionnera.
      sync.biometricReconnect = false;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.syncBiometricStoreFailed)),
      );
    }
  }

  /// Demande le mot de passe du compte de sync (une fois, pour le keystore).
  Future<String?> _askAccountPassword(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final ctrl = TextEditingController();
    var obscure = true;
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.syncBiometricStore),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.syncBiometricStoreHint,
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: ctrl,
                  obscureText: obscure,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: l10n.syncPassword,
                    suffixIcon: IconButton(
                      tooltip: l10n.show,
                      icon: Icon(
                        obscure ? Icons.visibility : Icons.visibility_off,
                      ),
                      onPressed: () => setDialogState(() => obscure = !obscure),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
    if (password == null || password.isEmpty) return null;
    return password;
  }

  /// Dialogue de changement du mot de passe maître du coffre.
  ///
  /// Le coffre est déjà déverrouillé : pas besoin du mot de passe actuel.
  /// Après le changement, le mot de passe stocké pour la biométrie est mis à
  /// jour (si activée) pour rester cohérent.
  Future<void> _showChangePasswordDialog(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    final settings = context.read<Settings>();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    var busy = false;
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.changePassword),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: newCtrl,
                  decoration: InputDecoration(labelText: l10n.newPassword),
                  obscureText: true,
                  enabled: !busy,
                ),
                const SizedBox(height: 8),
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: confirmCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.confirmNewPassword,
                  ),
                  obscureText: true,
                  enabled: !busy,
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final newPw = newCtrl.text;
                      if (newPw.isEmpty) {
                        setDialogState(() => error = l10n.required);
                        return;
                      }
                      if (newPw != confirmCtrl.text) {
                        setDialogState(() => error = l10n.passwordMismatch);
                        return;
                      }
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      var ok = false;
                      String? err;
                      try {
                        await vault.changePassword(newPw);
                        // Met à jour le mdp maître stocké pour la biométrie.
                        if (settings.biometricEnabled) {
                          await _storage.write(
                            key: 'master_password',
                            value: newPw,
                          );
                        }
                        ok = true;
                      } on Exception catch (e) {
                        // Erreur typée du coffre → phrase traduite ; sinon
                        // message brut de l'exception.
                        final vaultError = vault.error;
                        err = vaultError != null
                            ? failureText(l10n, vaultError)
                            : e.toString();
                      }
                      if (ok) {
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(l10n.passwordChanged)),
                          );
                        }
                      } else if (ctx.mounted) {
                        setDialogState(() {
                          busy = false;
                          error = err;
                        });
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.changePassword),
            ),
          ],
        ),
      ),
    );
  }

  /// Dialogue de connexion au serveur (création de compte ou login).
  ///
  /// Dialogue de connexion (création de compte ou login). L'adresse et l'email
  /// sont pré-remplis (mémorisés par le service, y compris après une
  /// déconnexion). Un point rouge/vert indique si le serveur est joignable.
  /// Reste ouvert en cas d'erreur : les valeurs saisies sont conservées.
  Future<void> _showConnectDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => const _ConnectDialog(),
    );
  }

  /// Dialogue de reconnexion : la session a expiré, on demande juste le mot
  /// de passe (le serveur + email sont déjà connus et conservés).
  ///
  /// Dialogue partagé avec l'indicateur « Hors ligne » de la barre supérieure
  /// (voir [showSyncReconnectDialog]) : il propose la biométrie quand elle est
  /// activée et qu'un mot de passe est mémorisé.
  Future<void> _showReconnectDialog(BuildContext context) =>
      showSyncReconnectDialog(context, biometric: _biometric);

  /// Dialogue de changement du mot de passe **du serveur** (compte de sync),
  /// distinct du mot de passe maître du coffre. Exige le mot de passe courant
  /// (vérifié par le serveur) + le nouveau (confirmé). Le jeton de session
  /// courant reste valide : pas de reconnexion ; les autres appareils sont
  /// déconnectés par le serveur.
  Future<void> _showChangeSyncPasswordDialog(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    var busy = false;
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.syncChangePassword),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  sync.serverUrl ?? '',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: currentCtrl,
                  decoration:
                      InputDecoration(labelText: l10n.syncCurrentPassword),
                  obscureText: true,
                  enabled: !busy,
                  autofocus: true,
                ),
                const SizedBox(height: 8),
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: newCtrl,
                  decoration:
                      InputDecoration(labelText: l10n.newPassword),
                  obscureText: true,
                  enabled: !busy,
                ),
                const SizedBox(height: 8),
                TextField(
                  onChanged: (_) => UserActivity.ping(),
                  controller: confirmCtrl,
                  decoration:
                      InputDecoration(labelText: l10n.confirmNewPassword),
                  obscureText: true,
                  enabled: !busy,
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final current = currentCtrl.text;
                      final next = newCtrl.text;
                      if (current.isEmpty || next.isEmpty) {
                        setDialogState(() => error = l10n.required);
                        return;
                      }
                      if (next != confirmCtrl.text) {
                        setDialogState(() => error = l10n.passwordMismatch);
                        return;
                      }
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await sync.changePassword(current, next);
                        if (ctx.mounted) Navigator.pop(ctx);
                      } on Exception catch (e) {
                        setDialogState(() {
                          busy = false;
                          error =
                              e is SyncException ? e.message : e.toString();
                        });
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.syncChangePassword),
            ),
          ],
        ),
      ),
    );
  }

  /// Dialogue de confirmation de suppression du compte (côté serveur) : le
  /// compte et le coffre stocké sont supprimés, puis l'état local est effacé.
  Future<void> _showDeleteAccountDialog(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    var busy = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(l10n.syncDeleteAccount),
          content: Text(l10n.syncDeleteAccountConfirm),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() => busy = true);
                      try {
                        await sync.deleteAccount();
                      } on Exception catch (_) {
                        // L'erreur est affichée dans la section Sync.
                      }
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.syncDeleteAccount),
            ),
          ],
        ),
      ),
    );

    // Suppression réussie : la config est effacée, le UI repasse en « Connecter ».
    if (confirmed == true && context.mounted) {
      // Attendu : l'effacement du cache des groupes (et des clés du keystore)
      // doit être terminé avant tout arrêt du processus.
      await context.read<GroupController>().clear();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.syncAccountDeleted)),
        );
      }
    }
  }

  /// Ouvre l'écran d'import CSV (mots de passe d'un navigateur).
  void _openImport() {
    Navigator.of(context).push(
      MaterialPageRoute<int>(builder: (_) => const ImportScreen()),
    );
  }

  /// Ouvre l'écran d'import KDBX (export KeePassXC/KeePass ou coffre
  /// MagicPassword) : lecture sur place, fusion sans perte dans un groupe.
  void _openKdbxImport() {
    Navigator.of(context).push(
      MaterialPageRoute<int>(builder: (_) => const KdbxImportScreen()),
    );
  }

  /// Exporte le coffre **chiffré et sans perte** (fichier KDBX/MagicPassword
  /// complet, rouvrable avec le mot de passe maître). Pas de dialogue
  /// d'avertissement « en clair » : le contenu est chiffré.
  Future<void> _exportKdbx() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final vault = context.read<VaultController>();
    try {
      final bytes = await vault.exportKdbx();
      final path = await writeKdbxFile(bytes);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(path == null ? l10n.exportCancelled : l10n.exportKdbxDone(path)),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.exportError('$e'))),
      );
    }
  }

  /// Exporte les mots de passe au format CSV des navigateurs.
  ///
  /// Deux avertissements : le fichier est **en clair** (dialogue de
  /// confirmation), et l'utilisateur doit le supprimer après import.
  Future<void> _exportCsv() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final vault = context.read<VaultController>();
    if (vault.allEntries.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.exportNothing)));
      return;
    }

    final confirmed = await confirmDialog(
      context,
      title: l10n.exportTitle,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(l10n.exportWarning)),
            ],
          ),
          // Les entrées GnuPG ne sont jamais exportées en clair : la perte
          // est annoncée ici plutôt que silencieuse (plan 2026-12-09).
          if (vault.gnupgEntryCount > 0) ...[
            const SizedBox(height: 8),
            Text(l10n.exportSkippedGnupg(vault.gnupgEntryCount)),
          ],
          // Idem pour les passkeys : l'entrée part, sa clé privée non
          // (décision 2026-12-10 — voir `VaultController.exportCsv`).
          if (vault.passkeyEntryCount > 0) ...[
            const SizedBox(height: 8),
            Text(l10n.exportWithheldPasskey(vault.passkeyEntryCount)),
          ],
          const SizedBox(height: 12),
          Text(
            l10n.exportDataHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      confirmLabel: l10n.exportAction,
    );
    if (!confirmed) return;

    try {
      final path = await writeCsvFile(vault.exportCsv());
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            path == null ? l10n.exportCancelled : l10n.exportDone(path),
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.exportError('$e'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final vault = context.watch<VaultController>();
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    // Serveur configuré mais session expirée : l'utilisateur doit se
    // reconnecter. On le signale dans le titre de la section Sync (rouge).
    final needsReconnect = sync.isConfigured && !sync.isAuthenticated;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // Apparence
          _SectionCard(
            title: l10n.appearance,
            icon: Icons.palette_outlined,
            children: [
              ListTile(
                leading: const Icon(Icons.brightness_auto),
                title: Text(l10n.theme),
                // Une seule liste : le mode sombre « AMOLED » (surfaces noires)
                // y figure comme un thème, plus comme une case à part.
                trailing: DropdownButton<AppThemeMode>(
                  value: settings.theme,
                  onChanged: (v) {
                    if (v != null) settings.theme = v;
                  },
                  items: [
                    DropdownMenuItem(
                      value: AppThemeMode.system,
                      child: Text(l10n.themeSystem),
                    ),
                    DropdownMenuItem(
                      value: AppThemeMode.light,
                      child: Text(l10n.themeLight),
                    ),
                    DropdownMenuItem(
                      value: AppThemeMode.dark,
                      child: Text(l10n.themeDark),
                    ),
                    DropdownMenuItem(
                      value: AppThemeMode.amoled,
                      child: Text(l10n.themeAmoled),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.format_size),
                title: Text(l10n.textSize),
                subtitle: Text(l10n.textSizeHint),
                // Deux boutons plutôt qu'un curseur : le pas est net et
                // borné, et chaque tap est une action identifiable (accessibilité).
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l10n.textSizeDecrease,
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: settings.canDecreaseTextScale
                          ? settings.decreaseTextScale
                          : null,
                    ),
                    Container(
                      constraints: const BoxConstraints(minWidth: 56),
                      alignment: Alignment.center,
                      child: Text(
                        '${settings.textScalePercent} %',
                        textAlign: TextAlign.center,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.textSizeIncrease,
                      icon: const Icon(Icons.add_circle_outline),
                      onPressed: settings.canIncreaseTextScale
                          ? settings.increaseTextScale
                          : null,
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.translate),
                title: Text(l10n.language),
                trailing: DropdownButton<Locale?>(
                  value: settings.locale,
                  onChanged: (v) => settings.locale = v,
                  items: [
                    DropdownMenuItem(
                      value: null,
                      child: Text(l10n.languageSystem),
                    ),
                    DropdownMenuItem(
                      value: Locale('fr'),
                      child: Text(l10n.languageFrench),
                    ),
                    DropdownMenuItem(
                      value: Locale('en'),
                      child: Text(l10n.languageEnglish),
                    ),
                    DropdownMenuItem(
                      value: Locale('de'),
                      child: Text(l10n.languageGerman),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Sécurité
          _SectionCard(
            title: l10n.security,
            icon: Icons.security_outlined,
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.fingerprint),
                title: Text(l10n.biometric),
                subtitle: Text(_biometricSubtitle(l10n)),
                value: settings.biometricEnabled &&
                    _biometricAvailability !=
                        BiometricAvailability.unavailable,
                onChanged: _biometricAvailability !=
                        BiometricAvailability.unavailable
                    ? (v) async {
                        settings.biometricEnabled = v;
                        if (!v) {
                          await _storage.delete(key: 'master_password');
                        } else {
                          final pw = context.read<VaultController>().masterPassword;
                          if (pw != null) {
                            await _storage.write(key: 'master_password', value: pw);
                          }
                        }
                      }
                    : null,
              ),
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: Text(l10n.changePassword),
                subtitle: Text(l10n.changePasswordHint),
                onTap: () => _showChangePasswordDialog(context),
              ),
              // Vérification des fuites (opt-in) : ajoute le filtre « Compromis »
              // au coffre. K-anonymat : seuls les 5 premiers caractères du
              // SHA-1 quittent l'appareil (voir sync/breach_api.dart).
              SwitchListTile(
                // Même bouclier × que la puce « Compromis » du coffre
                // (symétrique et centré ; l'ancien drapeau `report`
                // ressemblait à un « p » décalé).
                secondary: const Icon(Icons.gpp_bad),
                title: Text(l10n.breachCheck),
                subtitle: Text(l10n.breachCheckHint),
                value: settings.breachCheckEnabled,
                onChanged: (v) => settings.breachCheckEnabled = v,
              ),
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text(l10n.autoLock),
                trailing: DropdownButton<int>(
                  value: settings.autoLockMinutes,
                  onChanged: (v) {
                    if (v != null) settings.autoLockMinutes = v;
                  },
                  items: [
                    for (final m in Settings.autoLockOptions)
                      DropdownMenuItem(
                        value: m,
                        child: Text(m == 0 ? l10n.never : l10n.minutes(m)),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Sync
          _SectionCard(
            title: l10n.sync,
            icon: Icons.cloud_sync_outlined,
            trailing: needsReconnect
                ? Text(
                    l10n.syncNeedReconnect,
                    style: const TextStyle(
                      color: Colors.red,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : null,
            children: _buildSyncTiles(context),
          ),
          const SizedBox(height: 12),

          // Appareils : sessions du compte de sync (renommage, révocation) —
          // groupe dédié, sorti de la section Sync. Masqué sans session
          // active : sans connexion, il n'y a rien à gérer.
          if (sync.isAuthenticated) ...[
            _SectionCard(
              title: l10n.devices,
              icon: Icons.devices_other,
              children: [
                ListTile(
                  leading: const Icon(Icons.devices_other),
                  title: Text(l10n.yourDevices),
                  subtitle: Text(l10n.yourDevicesHint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const DevicesScreen(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],

          // Données
          _SectionCard(
            title: l10n.data,
            icon: Icons.storage_outlined,
            children: [
              // Taille du coffre (blob sauvegardé) vs le plafond de synchro
              // serveur : jauge + pourcentage + reste, pour savoir combien
              // de pièces jointes on peut encore ajouter.
              _VaultSizeRow(vault: vault, l10n: l10n),
              // Historique du coffre (versions serveur restaurables) : masqué
              // sans session active ; l'écran détecte lui-même un serveur qui
              // ne connaît pas la route (404).
              if (sync.isAuthenticated)
                ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(l10n.vaultHistory),
                  subtitle: Text(l10n.vaultHistoryHint),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const VaultHistoryScreen(),
                    ),
                  ),
                ),
              // Corbeille : les entrées supprimées, à restaurer ou supprimer
              // définitivement (compte identique au badge de l'écran principal).
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(l10n.trash),
                subtitle: Text(
                  vault.trashCount > 0
                      ? l10n.trashCount(vault.trashCount)
                      : l10n.trashEmpty,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const TrashScreen()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Import / Export : tous les mouvements de données du coffre
          // (imports CSV/KDBX, exports CSV/KDBX) — section dédiée, la section
          // Données ne garde que l'état du coffre (taille, historique, corbeille).
          _SectionCard(
            title: l10n.importExport,
            icon: Icons.import_export,
            children: [
              ListTile(
                leading: const Icon(Icons.file_upload_outlined),
                title: Text(l10n.importData),
                subtitle: Text(l10n.importDataHint),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openImport,
              ),
              // Import KDBX : export KeePassXC/KeePass ou coffre d'une autre
              // machine, fusionné sans perte dans un groupe dédié.
              ListTile(
                leading: const Icon(Icons.lock_open_outlined),
                title: Text(l10n.kdbxImportTitle),
                subtitle: Text(l10n.kdbxImportHint),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openKdbxImport,
              ),
              ListTile(
                leading: const Icon(Icons.file_download_outlined),
                title: Text(l10n.exportData),
                subtitle: Text(l10n.exportDataHint),
                trailing: const Icon(Icons.chevron_right),
                onTap: _exportCsv,
              ),
              // Export KDBX : sauvegarde complète chiffrée (le CSV est
              // en clair et partiell — celui-ci est sans perte).
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: Text(l10n.exportKdbx),
                subtitle: Text(l10n.exportKdbxHint),
                trailing: const Icon(Icons.chevron_right),
                onTap: _exportKdbx,
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

/// Taille du coffre (dernier blob sauvegardé) face au plafond de synchro
/// serveur ([maxVaultBlobBytes]) : jauge, pourcentage, utilisé/restant.
///
/// Couleur de la jauge : verte < 75 %, orange de 75 à 90 % — le budget
/// d'ajout de pièces jointes ([vaultAttachmentBudget]) est atteint à 90 %, au-delà
/// les ajouts sont refusés —, rouge au-delà : au plafond, le push est refusé
/// (413) et le coffre devient insynchronisable.
class _VaultSizeRow extends StatelessWidget {
  const _VaultSizeRow({required this.vault, required this.l10n});

  final VaultController vault;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final used = vault.lastSavedSize;
    final limit = maxVaultBlobBytes;
    final fraction = used / limit;
    final percent = (fraction * 100).round();
    final remaining = limit > used ? limit - used : 0;
    final color = fraction >= 0.9
        ? Colors.red
        : fraction >= 0.75
            ? Colors.orange
            : Colors.green;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.query_stats, size: 20, color: color),
              const SizedBox(width: 12),
              Expanded(child: Text(l10n.vaultSize)),
              Text(
                '$percent %',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: fraction.clamp(0.0, 1.0),
              minHeight: 6,
              color: color,
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.vaultSizeDetail(
              humanBytes(used),
              humanBytes(remaining),
              humanBytes(limit),
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.children,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  /// Contenu facultatif affiché à droite du titre (ex. avertissement
  /// « se reconnecter » en rouge).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 8),
                  trailing!,
                ],
              ],
            ),
            const Divider(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// État de la vérification de joignabilité du serveur (dialogue de connexion).
enum _ServerStatus { unknown, checking, ok, fail }

/// Petit point gris/orange/rouge/vert indiquant si le serveur est joignable,
/// affiché en suffixe du champ d'adresse du dialogue de connexion.
class _ServerStatusDot extends StatelessWidget {
  const _ServerStatusDot({required this.status, required this.l10n});

  final _ServerStatus status;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final (Color color, double size) = switch (status) {
      _ServerStatus.unknown => (Colors.grey.shade400, 8),
      _ServerStatus.checking => (Colors.orange, 8),
      _ServerStatus.ok => (Colors.green, 11),
      _ServerStatus.fail => (Colors.red, 11),
    };
    final dot = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
    final tooltip = switch (status) {
      _ServerStatus.unknown => '',
      _ServerStatus.checking => l10n.syncCheckingServer,
      _ServerStatus.ok => l10n.syncServerOk,
      _ServerStatus.fail => l10n.syncServerUnreachable,
    };
    if (tooltip.isEmpty) return dot;
    return Tooltip(message: tooltip, child: dot);
  }
}

/// Dialogue de connexion (création de compte ou login).
///
/// L'adresse et l'email sont pré-remplis (mémorisés par le service, y compris
/// après une déconnexion). Un point rouge/vert indique si le serveur est
/// joignable (vérifié en différé pendant la saisie). Reste ouvert en cas
/// d'erreur : les valeurs saisies sont conservées.
class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog();

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _pwCtrl;
  late final TextEditingController _regTokenCtrl;
  bool _isRegister = false;
  bool _busy = false;
  String? _error;
  _ServerStatus _serverStatus = _ServerStatus.unknown;
  Timer? _checkTimer;
  String _checkedUrl = '';

  @override
  void initState() {
    super.initState();
    final sync = context.read<SyncService>();
    _urlCtrl = TextEditingController(
      text: sync.serverUrl ?? sync.lastUrl ?? '',
    );
    _emailCtrl = TextEditingController(
      text: sync.email ?? sync.lastEmail ?? '',
    );
    _pwCtrl = TextEditingController();
    _regTokenCtrl = TextEditingController();
    // Vérifie le serveur dès l'ouverture (URL pré-remplie).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleCheck(_urlCtrl.text);
    });
  }

  @override
  void dispose() {
    _checkTimer?.cancel();
    _urlCtrl.dispose();
    _emailCtrl.dispose();
    _pwCtrl.dispose();
    _regTokenCtrl.dispose();
    super.dispose();
  }

  /// Vérifie la joignabilité de [url] en différé (500 ms après la dernière
  /// frappe) pour ne pas inonder le serveur pendant la saisie.
  void _scheduleCheck(String url) {
    _checkTimer?.cancel();
    final trimmed = url.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      _checkedUrl = trimmed;
      setState(() => _serverStatus = _ServerStatus.unknown);
      return;
    }
    if (!isAllowedServerUrl(trimmed)) {
      _checkedUrl = trimmed;
      setState(() => _serverStatus = _ServerStatus.fail);
      return;
    }
    if (trimmed == _checkedUrl && _serverStatus != _ServerStatus.checking) {
      return; // URL déjà vérifiée : inutile de relancer.
    }
    setState(() => _serverStatus = _ServerStatus.checking);
    _checkTimer = Timer(const Duration(milliseconds: 500), () async {
      _checkedUrl = trimmed;
      if (!mounted) return;
      final sync = context.read<SyncService>();
      final ok = await sync.checkUrlReachable(trimmed);
      if (mounted) {
        setState(
          () => _serverStatus = ok ? _ServerStatus.ok : _ServerStatus.fail,
        );
      }
    });
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    final sync = context.read<SyncService>();
    final url = _urlCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final pw = _pwCtrl.text;
    if (url.isEmpty || email.isEmpty || pw.isEmpty) {
      setState(() => _error = l10n.required);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await sync.connect(url, email, pw,
          register: _isRegister,
          registrationToken: _regTokenCtrl.text.trim());
      if (mounted) Navigator.pop(context);
    } on Exception catch (e) {
      // Le dialogue reste ouvert : les champs conservent les valeurs saisies,
      // l'erreur s'affiche en dessous.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = exceptionText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.syncConnect),
      // Contenu défilable : avec la note sur le mot de passe maître il dépasse
      // la hauteur d'une petite fenêtre.
      scrollable: true,
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _urlCtrl,
              enabled: !_busy,
              onChanged: (v) {
                UserActivity.ping();
                _scheduleCheck(v);
              },
              decoration: InputDecoration(
                labelText: 'https://…',
                hintText: 'https://sync.example.com',
                suffixIcon: _ServerStatusDot(
                  status: _serverStatus,
                  l10n: l10n,
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              onChanged: (_) => UserActivity.ping(),
              controller: _emailCtrl,
              enabled: !_busy,
              decoration: InputDecoration(labelText: l10n.syncEmail),
            ),
            const SizedBox(height: 8),
            TextField(
              onChanged: (_) => UserActivity.ping(),
              controller: _pwCtrl,
              enabled: !_busy,
              decoration: InputDecoration(labelText: l10n.syncPassword),
              obscureText: true,
            ),
            const SizedBox(height: 12),
            _MasterPasswordNote(l10n: l10n),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.syncCreateAccount),
              value: _isRegister,
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _isRegister = v ?? false),
            ),
            if (_isRegister) ...[
              const SizedBox(height: 8),
              TextField(
                onChanged: (_) => UserActivity.ping(),
                controller: _regTokenCtrl,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: l10n.syncRegistrationToken,
                  hintText: l10n.syncRegistrationTokenHint,
                ),
              ),
            ],
            DialogErrorText(_error),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        BusyFilledButton(
          busy: _busy,
          label: l10n.syncConnect,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// Note affichée dans le dialogue de connexion au serveur de sync.
///
/// Deux mots de passe cohabitent : celui du **compte serveur** (champ
/// au-dessus, il ne sert qu'à ouvrir la session) et le **mot de passe maître**
/// (il chiffre le coffre, le serveur ne le voit jamais). À la connexion, un
/// coffre serveur plus récent remplace le coffre local : c'est donc *son* mot
/// de passe maître qui déverrouille ensuite l'app — y compris s'il a été
/// changé depuis un autre appareil. D'où l'insistance : sans lui, rien n'est
/// récupérable.
class _MasterPasswordNote extends StatelessWidget {
  const _MasterPasswordNote({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.syncMasterPasswordNoteTitle,
                  style: text.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.syncMasterPasswordNote,
                  style: text.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
