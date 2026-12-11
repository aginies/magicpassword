import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/failure.dart';
import '../lock/user_activity.dart';
import '../state/group_controller.dart';
import '../sync/group_client.dart';
import '../sync/sync_format.dart';
import 'entry_detail_screen.dart';
import 'failure_text.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/empty_state.dart';
import 'widgets/entry_tile.dart';
import 'widgets/failure_panel.dart';
import 'widgets/group_code_dialog.dart';
import 'widgets/search_field.dart';
import 'widgets/text_input_dialog.dart';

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
  Failure? _error;
  bool _loading = true;

  /// Recherche en haut de la liste : le champ (contrôleur) et la requête
  /// appliquée ([GroupController.search]) vivent ici, pas dans le contrôleur —
  /// quitter l'écran doit vider le filtre du groupe.
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final groups = context.read<GroupController>();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await groups.open(widget.groupId);
    } on Failure catch (e) {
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
  /// la clé et affiche le nouveau QR à retransmettre). Hors ligne, la liste
  /// est inconnue (le détail provient de la copie locale) : un message le
  /// signale, l'ajout et la révocation sont désactivés.
  Future<void> _showMembers() async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final detail = groups.activeGroup;
    if (detail == null) return;
    final offline = groups.openedFromCache;
    final scheme = Theme.of(context).colorScheme;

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
              if (offline)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    l10n.groupMembersOffline,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              else
                for (final member in detail.members)
                  ListTile(
                    leading: Icon(
                      member.isOwner ? Icons.workspace_premium : Icons.person,
                    ),
                    title: Text(member.email),
                    subtitle: Text(
                      member.isOwner
                          ? l10n.groupRoleOwner
                          : l10n.groupRoleMember,
                    ),
                    trailing: detail.isOwner && member.email != groups.selfEmail
                        ? IconButton(
                            icon: const Icon(Icons.person_remove_outlined),
                            tooltip: l10n.groupRevoke,
                            onPressed: () => _revoke(sheet, member),
                          )
                        : null,
                  ),
              if (detail.isOwner && !offline)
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
    final email = await textInputDialog(
      context,
      title: l10n.groupAddMember,
      label: l10n.groupEmailLabel,
      hint: l10n.groupAddMemberHint,
      confirmLabel: l10n.groupAddMember,
      keyboardType: TextInputType.emailAddress,
    );
    if (email == null) return;
    try {
      await groups.addMember(email);
      if (sheet.mounted) Navigator.pop(sheet);
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupMemberAdded)));
    } on Failure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    }
  }

  Future<void> _revoke(BuildContext sheet, ShareGroupMember member) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.groupRevoke,
      content: Text(l10n.groupRevokeConfirm),
      confirmLabel: l10n.groupRevoke,
    );
    if (!confirmed) return;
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
    } on Failure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    }
  }

  Future<void> _toggleFavorite(Entry entry) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    entry.isFavorite = !entry.isFavorite;
    try {
      await groups.saveGroup();
    } on Failure catch (e) {
      // Échec (hors ligne, refus serveur…) : on retourne le drapeau, sinon
      // l'étoile resterait allumée sans que la modification soit persistée.
      // (Conflit : le coffre a été rechargé avec l'état distant, les
      // instances d'entrées ont changé — rien à retourner.)
      if (e.kind != FailureKind.groupConflict) {
        entry.isFavorite = !entry.isFavorite;
        if (mounted) setState(() {});
      }
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    }
  }

  /// Retire une entrée du groupe (pour tous les membres) : la copie est
  /// supprimée du coffre partagé, l'entrée personnelle de chacun reste
  /// intacte — c'est un « dés-partage », pas une mise à la corbeille.
  Future<void> _unshare(Entry entry) async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.groupUnshare,
      content: Text(l10n.groupUnshareMsg(entry.title)),
      confirmLabel: l10n.groupUnshare,
    );
    if (!confirmed) return;
    try {
      await groups.deleteEntry(entry);
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupUnshared)));
    } on Failure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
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
          if (groups.openedFromCache) _offlineBanner(context, groups),
          // Recherche : inutile (et bruyante) tant que le coffre n'est pas
          // ouvert ou qu'il est vide.
          if (groups.isGroupOpen && groups.entries.isNotEmpty)
            SearchField(
              controller: _searchCtrl,
              onQueryChanged: (v) => setState(() => _query = v),
              onCleared: () {
                UserActivity.ping();
                setState(() => _query = '');
              },
            ),
          Expanded(child: _body(context, groups, l10n)),
        ],
      ),
    );
  }

  /// Bandeau « hors ligne, lecture seule » : le coffre ouvert provient de la
  /// copie locale (ouverture sans réseau). Les modifications locales restent
  /// en mémoire et partiront à la prochaine sauvegarde en ligne. La date
  /// affichée est celle de la **copie du blob** (méta du cache), pas celle de
  /// la synchro de la liste — les deux peuvent différer.
  Widget _offlineBanner(BuildContext context, GroupController groups) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final cachedAt = groups.openedFromCacheAt;
    final text = l10n.groupOfflineReadonly(
      cachedAt != null
          ? formatSyncTime(cachedAt.millisecondsSinceEpoch,
              Localizations.localeOf(context).toString())
          : '',
    );
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 20, color: scheme.onTertiaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child:
                  Text(text, style: TextStyle(color: scheme.onTertiaryContainer)),
            ),
          ],
        ),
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
      final needsKey = error.kind == FailureKind.groupKeyStale ||
          error.kind == FailureKind.groupKeyMissing;
      return FailurePanel(
        icon: needsKey ? Icons.key_off_outlined : Icons.cloud_off_outlined,
        message: failureText(l10n, error),
        retryLabel: l10n.retry,
        onRetry: _open,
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
    final visible = groups.search(_query);
    if (visible.isEmpty) {
      // Des entrées existent, aucune ne correspond : le message « groupe vide »
      // serait faux, on reprend celui de la recherche du coffre personnel.
      return EmptyState(
        icon: Icons.search_off,
        title: l10n.emptyNoResults,
        hint: l10n.emptyNoResultsHint,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    // Hors ligne (ouverture depuis la copie locale) : le glisser-déposer
    // « retirer du groupe » est désactivé — l'écriture exige le serveur.
    final offline = groups.openedFromCache;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: visible.length,
      itemBuilder: (context, i) {
        final entry = visible[i];
        final tile = EntryTile(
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
        );
        if (offline) return tile;
        // Glisser vers la gauche = retirer du groupe (geste rapide, avec
        // confirmation) ; le même retrait reste accessible depuis la feuille
        // de détail, pour ceux qui ne devinent pas le geste.
        return Dismissible(
          key: ObjectKey(entry),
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
          child: tile,
        );
      },
    );
  }
}
