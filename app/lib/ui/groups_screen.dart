import 'package:magicpassword_core/magicpassword_core.dart' show GroupKeyCode;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import 'mono_font.dart';
import '../platform/camera.dart';
import '../state/group_controller.dart';
import '../sync/group_client.dart';
import 'group_detail_screen.dart';
import 'group_error_text.dart';
import 'widgets/group_code_dialog.dart';
import 'widgets/qr_scanner_screen.dart';

/// Réglages → **Groupes de partage** : liste des groupes du compte, création,
/// adhésion par QR/code, code de partage et sortie du groupe.
///
/// Un groupe est un coffre KDBX partagé côté serveur (même protocole que le
/// coffre personnel) : ici on ne manipule que les métadonnées et la clé, le
/// contenu s'ouvre dans [GroupDetailScreen].
class GroupsScreen extends StatefulWidget {
  const GroupsScreen({super.key, this.active = true});

  /// `true` quand l'écran est réellement sous les yeux de l'utilisateur.
  ///
  /// C'est un onglet du shell (`IndexedStack`) : son `initState` ne s'exécute
  /// qu'une fois, au déverrouillage. Repasser sur l'onglet doit rafraîchir la
  /// liste (un groupe a pu être créé ailleurs, ou la sync vient d'être
  /// configurée). Vrai par défaut : en écran poussé, il est toujours visible.
  final bool active;

  @override
  State<GroupsScreen> createState() => _GroupsScreenState();
}

class _GroupsScreenState extends State<GroupsScreen> {
  /// Dernier échec de transport (serveur injoignable, session expirée…).
  GroupException? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void didUpdateWidget(GroupsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      // Pas d'appel direct : `refresh()` notifie le contrôleur, et un
      // `markNeedsBuild` pendant la construction d'un widget est refusé par
      // `provider` (« setState() called during build »). On attend la fin de
      // la frame — l'écran est alors visible.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
  }

  /// Redessine la liste après une mutation (création, adhésion, sortie).
  ///
  /// Le [GroupController] a déjà remplacé sa liste : ce `setState` garantit le
  /// redessin sans dépendre du moment où sa notification arrive (reportée à la
  /// fin de la frame si elle tombe pendant une construction), et efface une
  /// éventuelle erreur de transport devenue caduque.
  void _redraw() {
    if (mounted) setState(() => _error = null);
  }

  Future<void> _refresh() async {
    final groups = context.read<GroupController>();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await groups.refresh();
    } on GroupException catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Demande un nom de groupe, puis crée le groupe (et son coffre vide).
  Future<void> _create() async {
    final l10n = AppLocalizations.of(context);
    final groups = context.read<GroupController>();
    final messenger = ScaffoldMessenger.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _CreateGroupDialog(),
    );
    if (name == null || !mounted) return;
    try {
      final id = await groups.createGroup(name);
      _redraw();
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupCreated(name))));
      // Le créateur est propriétaire de la clé : le QR s'affiche tout de
      // suite (c'est l'étape suivante — inviter), jamais une demande de scan.
      if (mounted) await _showCode(id, name);
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  /// Colle ou scanne un code de partage, puis rejoint le groupe.
  Future<void> _join() async {
    final l10n = AppLocalizations.of(context);
    final groups = context.read<GroupController>();
    final messenger = ScaffoldMessenger.of(context);
    final code = await showDialog<String>(
      context: context,
      builder: (_) => const _JoinGroupDialog(),
    );
    if (code == null || !mounted) return;
    try {
      await groups.join(code);
      _redraw();
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupJoined)));
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  /// Affiche le QR du code de partage (le propriétaire le transmet aux
  /// membres ; la clé ne passe pas par le serveur).
  Future<void> _showCode(int groupId, String groupName) async {
    final l10n = AppLocalizations.of(context);
    final groups = context.read<GroupController>();
    final messenger = ScaffoldMessenger.of(context);
    final code = await groups.storedCode(groupId);
    if (!mounted) return;
    if (code == null) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupNoKey)));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => GroupCodeDialog(code: code, groupName: groupName),
    );
  }

  Future<void> _leave(ShareGroup group) async {
    final l10n = AppLocalizations.of(context);
    final groups = context.read<GroupController>();
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.groupLeave),
        content: Text(l10n.groupLeaveConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.groupLeave),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await groups.leave(group.id);
      _redraw();
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  void _open(ShareGroup group) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GroupDetailScreen(
          groupId: group.id,
          groupName: group.name,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final groups = context.watch<GroupController>();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.groupsTitle),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_scanner),
            tooltip: l10n.groupJoin,
            onPressed: _join,
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: l10n.groupCreate,
            onPressed: _create,
          ),
        ],
      ),
      body: Column(
        children: [
          if (groups.isBusy) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _body(context, groups)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, GroupController groups) {
    final l10n = AppLocalizations.of(context);
    final error = _error;
    if (_loading && groups.groups.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (error != null && groups.groups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(groupErrorText(l10n, error), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.refresh),
                label: Text(l10n.retry),
                onPressed: _refresh,
              ),
            ],
          ),
        ),
      );
    }
    if (groups.groups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.groups_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(l10n.groupsEmpty, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(
                l10n.groupsHint,
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: groups.groups.length,
        itemBuilder: (context, i) {
          final group = groups.groups[i];
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: ListTile(
              leading: const Icon(Icons.groups_outlined),
              title: Text(group.name),
              subtitle: Text(
                group.isOwner ? l10n.groupRoleOwner : l10n.groupRoleMember,
              ),
              trailing: PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'code') _showCode(group.id, group.name);
                  if (v == 'leave') _leave(group);
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'code',
                    child: ListTile(
                      leading: const Icon(Icons.qr_code_2),
                      title: Text(l10n.groupShareQr),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'leave',
                    child: ListTile(
                      leading: const Icon(Icons.logout),
                      title: Text(l10n.groupLeave),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
              onTap: () => _open(group),
            ),
          );
        },
      ),
    );
  }
}

/// Dialogue « nom du groupe » → renvoie le nom saisi (ou `null`).
class _CreateGroupDialog extends StatefulWidget {
  const _CreateGroupDialog();

  @override
  State<_CreateGroupDialog> createState() => _CreateGroupDialogState();
}

class _CreateGroupDialogState extends State<_CreateGroupDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final name = _controller.text.trim();
    return AlertDialog(
      title: Text(l10n.groupCreate),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: l10n.groupNameLabel),
            onChanged: (_) {
              UserActivity.ping();
              setState(() {});
            },
            onSubmitted: (_) {
              if (name.isNotEmpty) Navigator.pop(context, name);
            },
          ),
          const SizedBox(height: 12),
          Text(l10n.groupCreateHint, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: name.isEmpty ? null : () => Navigator.pop(context, name),
          child: Text(l10n.create),
        ),
      ],
    );
  }
}

/// Dialogue « code de partage » : **scanner le QR** (mobile) ou coller le code.
///
/// Sur un téléphone, le scan est le chemin normal — le bouton est donc plein
/// largeur au-dessus du champ, et un code `MPG1` valide referme le dialogue et
/// rejoint le groupe directement (pas de seconde validation : le QR contient
/// déjà un checksum, un scan réussi ne peut pas être une faute de frappe).
class _JoinGroupDialog extends StatefulWidget {
  const _JoinGroupDialog();

  @override
  State<_JoinGroupDialog> createState() => _JoinGroupDialogState();
}

class _JoinGroupDialogState extends State<_JoinGroupDialog> {
  final _controller = TextEditingController();

  /// Le dernier code saisi/collé n'est pas un code de groupe : on le dit sous
  /// le champ plutôt que de laisser « Rejoindre » échouer côté contrôleur.
  bool _invalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static bool _isGroupCode(String text) {
    try {
      GroupKeyCode.decode(text);
      return true;
    } on FormatException {
      return false;
    }
  }

  Future<void> _scan() async {
    final l10n = AppLocalizations.of(context);
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => QrScannerScreen(
          title: l10n.groupJoin,
          message: l10n.groupScanHint,
        ),
      ),
    );
    if (!mounted || raw == null) return;
    final code = raw.trim();
    _controller.text = code;
    if (_isGroupCode(code)) {
      Navigator.pop(context, code);
      return;
    }
    // QR d'un autre type (2FA, partage de secret…) : on garde le texte dans le
    // champ pour que l'utilisateur voie ce qu'il a scanné et réessaie.
    setState(() => _invalid = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final code = _controller.text.trim();
    return AlertDialog(
      title: Text(l10n.groupJoin),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            hasCamera ? l10n.groupJoinHint : l10n.groupJoinHintPaste,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (hasCamera) ...[
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.qr_code_scanner),
              label: Text(l10n.groupScanQr),
              onPressed: _scan,
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            // Sur mobile la caméra suffit : ouvrir le clavier cacherait le
            // bouton de scan. Ailleurs, le collage est le seul chemin.
            autofocus: !hasCamera,
            maxLines: 3,
            minLines: 1,
            style: MonoFont.style(fontSize: 12),
            decoration: InputDecoration(
              labelText: l10n.groupCodeLabel,
              errorText: _invalid ? l10n.groupCodeInvalid : null,
            ),
            onChanged: (value) {
              UserActivity.ping();
              setState(() => _invalid = value.trim().isNotEmpty &&
                  !_isGroupCode(value.trim()));
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: code.isEmpty ? null : () => Navigator.pop(context, code),
          child: Text(l10n.groupJoinAction),
        ),
      ],
    );
  }
}
