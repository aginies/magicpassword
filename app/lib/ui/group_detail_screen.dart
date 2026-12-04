import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../state/group_controller.dart';
import '../sync/group_client.dart';
import 'entry_detail_screen.dart';
import 'group_error_text.dart';
import 'widgets/entry_tile.dart';
import 'widgets/group_code_dialog.dart';

/// Coffre d'un groupe de partage : la liste des entrées partagées, les
/// membres et le code de partage (rotation incluse).
///
/// L'ouverture se fait ici (et pas dans la liste) : un appui sur un groupe
/// lance le `pull` du blob + le déchiffrement avec `K_g` ; l'échec éventuel
/// (clé périmée après révocation, réseau) s'affiche dans cet écran avec
/// l'action qui va bien.
class GroupDetailScreen extends StatefulWidget {
  const GroupDetailScreen({
    super.key,
    required this.groupId,
    required this.groupName,
  });

  final int groupId;
  final String groupName;

  @override
  State<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends State<GroupDetailScreen> {
  GroupException? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  Future<void> _open() async {
    final groups = context.read<GroupController>();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await groups.open(widget.groupId);
    } on GroupException catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showCode() async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final code = await groups.storedCode(widget.groupId);
    if (!mounted) return;
    if (code == null) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupNoKey)));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => GroupCodeDialog(code: code, groupName: widget.groupName),
    );
  }

  /// Feuille « membres » : ajout (propriétaire), révocation (qui fait tourner
  /// la clé et affiche le nouveau QR à retransmettre).
  Future<void> _showMembers() async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final detail = groups.activeGroup;
    if (detail == null) return;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(l10n.groupMembers),
                subtitle: Text(
                  detail.isOwner ? l10n.groupRoleOwner : l10n.groupRoleMember,
                ),
              ),
              for (final member in detail.members)
                ListTile(
                  leading: Icon(
                    member.isOwner ? Icons.workspace_premium : Icons.person,
                  ),
                  title: Text(member.email),
                  subtitle: Text(
                    member.isOwner ? l10n.groupRoleOwner : l10n.groupRoleMember,
                  ),
                  trailing: detail.isOwner && member.email != groups.selfEmail
                      ? IconButton(
                          icon: const Icon(Icons.person_remove_outlined),
                          tooltip: l10n.groupRevoke,
                          onPressed: () => _revoke(sheet, member),
                        )
                      : null,
                ),
              if (detail.isOwner)
                ListTile(
                  leading: const Icon(Icons.person_add_alt),
                  title: Text(l10n.groupAddMember),
                  subtitle: Text(l10n.groupAddMemberHint),
                  onTap: () => _addMember(sheet),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _addMember(BuildContext sheet) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final email = await showDialog<String>(
      context: context,
      builder: (_) => const _EmailDialog(),
    );
    if (email == null) return;
    try {
      await groups.addMember(email);
      if (sheet.mounted) Navigator.pop(sheet);
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupMemberAdded)));
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  Future<void> _revoke(BuildContext sheet, ShareGroupMember member) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.groupRevoke),
        content: Text(l10n.groupRevokeConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.groupRevoke),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final fresh = await groups.removeMember(member.userId);
      if (sheet.mounted) Navigator.pop(sheet);
      // La clé a tourné : le propriétaire rediffuse le nouveau code.
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) =>
            GroupCodeDialog(code: fresh, groupName: widget.groupName),
      );
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  Future<void> _toggleFavorite(Entry entry) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    entry.isFavorite = !entry.isFavorite;
    try {
      await groups.saveGroup();
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  /// Retire une entrée du groupe (pour tous les membres) : la copie est
  /// supprimée du coffre partagé, l'entrée personnelle de chacun reste
  /// intacte — c'est un « dés-partage », pas une mise à la corbeille.
  Future<void> _unshare(Entry entry) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.groupUnshare),
        content: Text(l10n.groupUnshareMsg(entry.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.groupUnshare),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await groups.deleteEntry(entry);
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupUnshared)));
    } on GroupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(groupErrorText(l10n, e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final groups = context.watch<GroupController>();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.groupName),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_2),
            tooltip: l10n.groupShareQr,
            onPressed: _showCode,
          ),
          IconButton(
            icon: const Icon(Icons.people_outline),
            tooltip: l10n.groupMembers,
            onPressed: _showMembers,
          ),
        ],
      ),
      body: Column(
        children: [
          if (groups.isBusy) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _body(context, groups, l10n)),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    GroupController groups,
    AppLocalizations l10n,
  ) {
    final error = _error;
    if (_loading && !groups.isGroupOpen) {
      return const Center(child: CircularProgressIndicator());
    }
    if (error != null) {
      // Clé périmée / absente : le seul remède est de rescanner le QR.
      final needsKey = error.kind == GroupErrorKind.keyStale ||
          error.kind == GroupErrorKind.keyMissing;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                needsKey ? Icons.key_off_outlined : Icons.cloud_off_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(groupErrorText(l10n, error), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.refresh),
                label: Text(l10n.retry),
                onPressed: _open,
              ),
            ],
          ),
        ),
      );
    }
    if (groups.entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.groupEntriesEmpty, textAlign: TextAlign.center),
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: groups.entries.length,
      itemBuilder: (context, i) {
        final entry = groups.entries[i];
        // Glisser vers la gauche = retirer du groupe (geste rapide, avec
        // confirmation) ; le même retrait reste accessible depuis la feuille
        // de détail, pour ceux qui ne devinent pas le geste.
        return Dismissible(
          key: ValueKey('group-entry-$i-${entry.title}'),
          direction: DismissDirection.endToStart,
          background: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(
              color: scheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_off, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Text(
                  l10n.groupUnshare,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ],
            ),
          ),
          // Le retrait réel est fait ici et `false` est renvoyé : c'est le
          // contrôleur (notifyListeners après la sauvegarde) qui fait
          // disparaître la ligne. Renvoyer `true` laisserait Dismissible
          // avec un enfant encore présent pendant l'aller-retour réseau.
          confirmDismiss: (_) async {
            await _unshare(entry);
            return false;
          },
          child: EntryTile(
            entry: entry,
            // Même écran de détail que dans le coffre personnel : le contenu
            // d'une entrée partagée se lit comme n'importe quelle autre
            // (TOTP vivant, force du mot de passe, champs du type…). Seules
            // les actions diffèrent — d'où le nom du groupe passé en plus.
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => EntryDetailScreen(
                  entry: entry,
                  groupName: widget.groupName,
                ),
              ),
            ),
            onFavorite: () => _toggleFavorite(entry),
          ),
        );
      },
    );
  }
}

class _EmailDialog extends StatefulWidget {
  const _EmailDialog();

  @override
  State<_EmailDialog> createState() => _EmailDialogState();
}

class _EmailDialogState extends State<_EmailDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final email = _controller.text.trim();
    return AlertDialog(
      title: Text(l10n.groupAddMember),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(labelText: l10n.groupEmailLabel),
            onChanged: (_) {
              UserActivity.ping();
              setState(() {});
            },
            onSubmitted: (_) {
              if (email.isNotEmpty) Navigator.pop(context, email);
            },
          ),
          const SizedBox(height: 12),
          Text(
            l10n.groupAddMemberHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: email.isEmpty ? null : () => Navigator.pop(context, email),
          child: Text(l10n.groupAddMember),
        ),
      ],
    );
  }
}
