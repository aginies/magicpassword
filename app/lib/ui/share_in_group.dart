import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart' show Entry;
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/failure.dart';
import '../state/group_controller.dart';
import '../state/vault_controller.dart';
import '../sync/group_client.dart';
import 'failure_text.dart';

/// Préfixe du tag ajouté à l'entrée **personnelle** quand elle est copiée dans
/// un groupe (`partagé:<nom>`). Sert de repère visuel dans la liste du coffre ;
/// aucun stockage supplémentaire n'est créé.
const String sharedTagPrefix = 'partagé:';

/// Menu « Partager dans un groupe… » d'une entrée du coffre personnel.
///
/// Le partage est une **copie** : le coffre du groupe reçoit title/user/
/// password/url/notes/tags/TOTP/passkey/champs perso, et l'entrée personnelle
/// reçoit un tag `partagé:<groupe>` pour retrouver d'où vient la copie.
Future<void> shareEntryInGroup(BuildContext context, Entry entry) async {
  final l10n = AppLocalizations.of(context);
  final groups = context.read<GroupController>();
  final vault = context.read<VaultController>();
  final messenger = ScaffoldMessenger.of(context);

  // La liste peut être vide avant le premier `refresh` (écran Groupes jamais
  // ouvert) : on la charge ici pour proposer les groupes du compte.
  try {
    if (groups.groups.isEmpty) await groups.refresh();
  } on Failure catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    return;
  }
  if (!context.mounted) return;
  if (groups.groups.isEmpty) {
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.groupNoGroupsForShare)),
    );
    return;
  }

  final hasTotp = (entry.otpAuth ?? '').trim().isNotEmpty;
  final chosen = await showDialog<ShareGroup>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.shareInGroup),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasTotp) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_outlined,
                    size: 20,
                    color: Theme.of(ctx).colorScheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.shareInGroupTotpWarning,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            for (final group in groups.groups)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.groups_outlined),
                title: Text(group.name),
                subtitle: Text(
                  group.isOwner ? l10n.groupRoleOwner : l10n.groupRoleMember,
                ),
                onTap: () => Navigator.pop(ctx, group),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l10n.cancel),
        ),
      ],
    ),
  );
  if (chosen == null) return;

  try {
    if (groups.activeGroup?.id != chosen.id) await groups.open(chosen.id);
    await groups.shareEntry(entry);
    await vault.addTag(entry, '$sharedTagPrefix${chosen.name}');
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.groupSharedIn(chosen.name))),
    );
  } on Failure catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
  }
}
