import 'dart:async';

import 'package:file_selector/file_selector.dart' show openFile;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/failure.dart';
import '../state/group_controller.dart';
import '../state/vault_controller.dart';
import 'entry_edit_screen.dart';
import 'failure_text.dart';
import 'kdbx_file.dart' show writeBytesFile;
import 'mono_font.dart';
import 'open_url.dart';
import 'share_in_group.dart';
import 'share_screen.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/copy_secret.dart';
import 'widgets/entry_type_filter.dart';
import 'widgets/section_title.dart';
import 'widgets/secret_text.dart';
import 'widgets/strength_meter.dart';

/// Écran de détail d'une entrée : champs, mot de passe (afficher/copier),
/// mètre de force, champs du type, champs personnalisés.
///
/// La **même vue** sert au coffre personnel et aux coffres de groupes : seule
/// la barre d'actions change (une entrée de groupe ne se modifie pas et ne
/// s'efface pas localement — elle se retire du groupe).
class EntryDetailScreen extends StatefulWidget {
  const EntryDetailScreen({super.key, required this.entry, this.groupName});

  final Entry entry;

  /// Nom du groupe quand l'entrée vient d'un **coffre de groupe**. `null` pour
  /// une entrée du coffre personnel.
  ///
  /// En mode groupe, les actions passent par le [GroupController] : favori
  /// (sauvegarde du coffre partagé) et « Retirer du groupe ». Modifier /
  /// partager / supprimer n'ont pas de sens ici (le supprimer localement
  /// reviendrait à vider le groupe pour tout le monde sans le dire).
  final String? groupName;

  @override
  State<EntryDetailScreen> createState() => _EntryDetailScreenState();
}

class _EntryDetailScreenState extends State<EntryDetailScreen> {
  bool _showPassword = false;

  /// `true` quand l'entrée appartient à un coffre de groupe (lecture seule,
  /// actions côté [GroupController]).
  bool get _inGroup => widget.groupName != null;

  /// Duplique l'entrée dans le coffre personnel (action du menu — la même
  /// copie que le glissement latéral de la liste : découverte et
  /// accessibilité, le geste n'ayant pas d'équivalent sémantique).
  ///
  /// Snackbar informatif sans action : la copie (« … (copie) ») est déjà dans
  /// la liste, une proposition « Ouvrir » éphémère ajoutait une fenêtre
  /// cliquable dont la disparition surprenait.
  Future<void> _duplicate() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final copy = await context.read<VaultController>().duplicateEntry(
      widget.entry,
      titleSuffix: l10n.titleCopySuffix,
    );
    if (copy == null || !mounted) return;
    unawaited(HapticFeedback.selectionClick());
    messenger.showSnackBar(SnackBar(content: Text(l10n.entryDuplicated)));
  }

  Future<void> _delete() async {
    final vault = context.read<VaultController>();
    final l10n = AppLocalizations.of(context);
    unawaited(HapticFeedback.mediumImpact());
    final confirmed = await confirmDialog(
      context,
      title: l10n.deleteEntryTitle,
      content: Text(l10n.deleteEntryMsg(widget.entry.title)),
      confirmLabel: l10n.delete,
    );
    if (!confirmed || !mounted) return;
    if (!vault.isUnlocked) return;
    final messenger = ScaffoldMessenger.of(context);
    final entry = widget.entry;
    await vault.deleteEntry(entry);
    if (mounted) Navigator.of(context).pop();
    // Simple constat, sans action : le retour arrière est la corbeille (le
    // messenger est celui de la racine, il survit au pop de cet écran).
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.entryDeleted(1))),
    );
  }

  /// Ajoute une pièce jointe : sélecteur de fichier, lecture des octets,
  /// écriture dans l'entrée + sauvegarde du coffre.
  Future<void> _addAttachment() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final file = await openFile();
    if (file == null || !mounted) return;
    // Garde-fou rapide avant lecture : un fichier au-dessus du plafond par
    // pièce jointe est refusé sans être chargé en mémoire.
    final length = await file.length();
    if (!mounted) return;
    if (length > maxAttachmentBytes) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            l10n.attachmentTooLarge(
              file.name,
              humanBytes(length),
              humanBytes(maxAttachmentBytes),
            ),
          ),
        ),
      );
      return;
    }
    setState(() {});
    try {
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      final vault = context.read<VaultController>();
      await vault.setAttachment(widget.entry, file.name, bytes);
      if (mounted) setState(() {});
    } on AttachmentLimitException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(_attachmentLimitMessage(l10n, e))),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.attachmentAddError('$e'))),
      );
    }
  }

  /// Message localisé d'une [AttachmentLimitException].
  String _attachmentLimitMessage(
    AppLocalizations l10n,
    AttachmentLimitException e,
  ) {
    return switch (e.kind) {
      AttachmentLimitKind.perFile => l10n.attachmentTooLarge(
        e.fileName,
        humanBytes(e.size),
        humanBytes(e.limit),
      ),
      AttachmentLimitKind.vaultBudget => l10n.attachmentVaultLimit(
        e.fileName,
        humanBytes(e.size),
        humanBytes(e.limit),
      ),
    };
  }

  /// Supprime une pièce jointe (confirmation, puis sauvegarde du coffre).
  Future<void> _removeAttachment(String name) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.attachmentRemoveTitle,
      content: Text(l10n.attachmentRemoveConfirm(name)),
      confirmLabel: l10n.attachmentRemove,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {});
    await context.read<VaultController>().removeAttachment(
      widget.entry,
      name,
    );
    if (mounted) setState(() {});
  }

  /// Favori : coffre personnel, ou sauvegarde du coffre partagé en mode groupe.
  Future<void> _toggleFavorite() async {
    final entry = widget.entry;
    if (!_inGroup) {
      await context.read<VaultController>().toggleFavorite(entry);
      return;
    }
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    entry.isFavorite = !entry.isFavorite;
    setState(() {});
    try {
      await groups.saveGroup();
    } on Failure catch (e) {
      if (!mounted) return;
      // `conflict` : le coffre du groupe a été remplacé par la version du
      // serveur, donc l'entrée de cet écran n'appartient plus au coffre
      // courant — on retourne à la liste, qui affiche la version à jour.
      if (e.kind == FailureKind.groupConflict) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.groupConflictReloaded)),
        );
        Navigator.of(context).pop();
        return;
      }
      // Échec (hors ligne, refus serveur…) : on retourne le drapeau, sinon
      // l'étoile resterait allumée sans que la modification soit persistée.
      entry.isFavorite = !entry.isFavorite;
      setState(() {});
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    }
  }

  /// Retire l'entrée du groupe (geste destructeur pour les autres membres :
  /// confirmation, puis fermeture de l'écran).
  Future<void> _unshare() async {
    final groups = context.read<GroupController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final entry = widget.entry;
    final confirmed = await confirmDialog(
      context,
      title: l10n.groupUnshare,
      content: Text(l10n.groupUnshareMsg(entry.title)),
      confirmLabel: l10n.groupUnshare,
    );
    if (!confirmed || !mounted) return;
    try {
      await groups.deleteEntry(entry);
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(l10n.groupUnshared)));
      Navigator.of(context).pop();
    } on Failure catch (e) {
      if (!mounted) return;
      // `conflict` : le retrait a été rejoué sur la version serveur.
      if (e.kind == FailureKind.groupConflict) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.groupConflictReloaded)),
        );
        Navigator.of(context).pop();
        return;
      }
      messenger.showSnackBar(SnackBar(content: Text(failureText(l10n, e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final e = widget.entry;
    final groupName = widget.groupName;
    final password = e.password ?? '';
    // Type effectif (persisté ou déduit des champs) : rappelé en tête de
    // l'écran — le titre seul ne dit pas de quel type l'entrée est.
    final (typeLabel, typeIcon) = entryTypeMeta(e.resolvedType, l10n);

    final hasCard = e.cardNumber.isNotEmpty || e.cardName.isNotEmpty;
    final hasIdentity = e.fullName.isNotEmpty || e.email.isNotEmpty;
    // Type « Clé API » : la clé est le secret principal, affichée avant le
    // mot de passe (voir `EntryType.apiKey` dans le cœur).
    final isApiKey = e.resolvedType == EntryType.apiKey;

    // TOTP : on analyse l'URI une fois ; si elle est invalide on affiche
    // simplement la chaîne brute plutôt que de planter l'écran.
    final otpAuth = e.otpAuth;
    OtpAuth? otp;
    if (otpAuth != null && otpAuth.trim().isNotEmpty) {
      try {
        otp = OtpAuth.parse(otpAuth);
      } on FormatException {
        otp = null;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(e.title.isEmpty ? l10n.entry : e.title),
        actions: [
          IconButton(
            icon: Icon(e.isFavorite ? Icons.star : Icons.star_border),
            color: e.isFavorite ? Colors.amber : scheme.onSurfaceVariant,
            tooltip: l10n.favorite,
            onPressed: _toggleFavorite,
          ),
          // Menu d'actions : deux jeux. Une entrée de groupe ne s'édite pas ici
          // et ne se partage pas (elle est déjà partagée) — la seule action
          // destructive est le retrait du groupe, pour tous les membres.
          if (_inGroup)
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'unshare') _unshare();
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'unshare',
                  child: ListTile(
                    leading: const Icon(Icons.link_off),
                    title: Text(l10n.groupUnshare),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            )
          else
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'edit') {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => EntryEditScreen(entry: e),
                    ),
                  );
                } else if (v == 'share') {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ShareScreen(entry: e),
                    ),
                  );
                } else if (v == 'group') {
                  shareEntryInGroup(context, e);
                } else if (v == 'duplicate') {
                  _duplicate();
                } else if (v == 'delete') {
                  _delete();
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'edit',
                  child: ListTile(
                    leading: const Icon(Icons.edit),
                    title: Text(l10n.edit),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'share',
                  child: ListTile(
                    leading: const Icon(Icons.near_me),
                    title: Text(l10n.shareTitle),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'group',
                  child: ListTile(
                    leading: const Icon(Icons.groups_outlined),
                    title: Text(l10n.shareInGroup),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'duplicate',
                  child: ListTile(
                    leading: const Icon(Icons.copy_all),
                    title: Text(l10n.duplicate),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: Text(l10n.delete),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Entrée de groupe : d'où elle vient (et donc pourquoi elle est en
          // lecture seule, sans les actions du coffre personnel).
          if (groupName != null) ...[
            Row(
              children: [
                Icon(Icons.groups_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    groupName,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],

          // Type d'entrée (Web, Identité, Carte, Clé API, …)
          Row(
            children: [
              Icon(typeIcon, size: 20, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                typeLabel,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Identité principale
          if (e.username.isNotEmpty)
            _InfoRow(
              icon: Icons.person,
              label: l10n.usernameField,
              value: e.username,
              onCopy: () => copySecret(context, e.username, l10n.usernameField),
            ),
          if (e.url.isNotEmpty)
            _InfoRow(
              icon: Icons.language,
              label: l10n.urlField,
              value: e.url,
              onCopy: () => copySecret(context, e.url, l10n.urlField),
              // http/https uniquement (openableUrl) : une URL ssh://, …
              // n'affiche pas le bouton.
              onOpen: openableUrl(e.url) == null
                  ? null
                  : () => openInBrowser(context, e.url),
            ),
          if (e.email.isNotEmpty)
            _InfoRow(
              icon: Icons.email,
              label: l10n.email,
              value: e.email,
              onCopy: () => copySecret(context, e.email, l10n.email),
            ),

          // Code TOTP (2FA)
          if (otp != null) ...[
            const SizedBox(height: 16),
            _TotpCodeCard(
              otp: otp,
              onCopy: (code) => copySecret(context, code, l10n.totpCode),
            ),
          ] else if (otpAuth != null && otpAuth.trim().isNotEmpty) ...[
            const SizedBox(height: 16),
            _InfoRow(
              icon: Icons.qr_code_2,
              label: l10n.totpUriField,
              value: otpAuth,
              onCopy: () => copySecret(context, otpAuth, l10n.totpUriField),
            ),
          ],

          // Clé API du type « Clé API » : secret principal, donc placé avant
          // le mot de passe.
          if (isApiKey && e.apiKey.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SecretDisplay(
              label: l10n.apiKey,
              value: e.apiKey,
              icon: Icons.key,
              onCopy: () => copySecret(context, e.apiKey, l10n.apiKey),
            ),
          ],

          // Mot de passe (absent pour une carte ou une identité)
          if (password.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: SecretText(
                            value: password,
                            visible: _showPassword,
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            _showPassword
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          tooltip: _showPassword ? l10n.hide : l10n.show,
                          onPressed: () =>
                              setState(() => _showPassword = !_showPassword),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy_outlined),
                          tooltip: l10n.copy,
                          onPressed: password.isEmpty
                              ? null
                              : () => copySecret(
                                  context,
                                  password,
                                  l10n.passwordField,
                                ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    StrengthMeterWidget(
                      password: password,
                      visible: password.isNotEmpty,
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Clé API optionnelle des autres types (serveur, base de données,
          // web… : un jeton d'accès peut s'ajouter au mot de passe)
          if (!isApiKey && e.apiKey.isNotEmpty) ...[
            const SizedBox(height: 16),
            _SecretDisplay(
              label: l10n.apiKey,
              value: e.apiKey,
              icon: Icons.api,
              onCopy: () => copySecret(context, e.apiKey, l10n.apiKey),
            ),
          ],

          // Passkey (attributs KPEX_PASSKEY_*, convention KeePassXC) : affiché
          // et conservé, mais pas encore utilisable depuis l'app (création et
          // usage : extension, phase 2). Critère : AU MOINS un attribut (même
          // partiel) — comme le formulaire d'édition, sinon une entrée à
          // relying party seule serait invisible ici.
          if (e.hasAnyPasskey) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.passkeySection, top: 0),
            if (e.passkeyRelyingParty.isNotEmpty)
              _InfoRow(
                icon: Icons.language,
                label: l10n.passkeyRelyingParty,
                value: e.passkeyRelyingParty,
                onCopy: () => copySecret(
                  context,
                  e.passkeyRelyingParty,
                  l10n.passkeyRelyingParty,
                ),
              ),
            if (e.passkeyUsername.isNotEmpty)
              _InfoRow(
                icon: Icons.person,
                label: l10n.passkeyUsername,
                value: e.passkeyUsername,
                onCopy: () => copySecret(
                  context,
                  e.passkeyUsername,
                  l10n.passkeyUsername,
                ),
              ),
            if (e.passkeyCredentialId.isNotEmpty)
              _InfoRow(
                icon: Icons.fingerprint,
                label: l10n.passkeyCredentialId,
                value: e.passkeyCredentialId,
                onCopy: () => copySecret(
                  context,
                  e.passkeyCredentialId,
                  l10n.passkeyCredentialId,
                ),
              ),
            if (e.passkeyUserHandle.isNotEmpty)
              _InfoRow(
                icon: Icons.badge,
                label: l10n.passkeyUserHandle,
                value: e.passkeyUserHandle,
                onCopy: () => copySecret(
                  context,
                  e.passkeyUserHandle,
                  l10n.passkeyUserHandle,
                ),
              ),
            if (e.passkeyPrivateKeyPem.isNotEmpty)
              _InfoRow(
                icon: Icons.lock,
                label: l10n.passkeyPrivateKey,
                value: l10n.passkeyPrivateKeyStored,
              ),
          ],

          // Clé GnuPG : empreinte + matériel armored. La clé publique n'est
          // pas un secret (affichage en clair), la clé privée et la phrase
          // secrète sont masquées par défaut ( widgets secret ).
          if (e.hasGnupg) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.gnupgSection, top: 0),
            if (e.gnupgFingerprint.isNotEmpty)
              _InfoRow(
                icon: Icons.fingerprint,
                label: l10n.gnupgFingerprint,
                value: e.gnupgFingerprint,
                onCopy: () => copySecret(
                  context,
                  e.gnupgFingerprint,
                  l10n.gnupgFingerprint,
                ),
              ),
            if (e.gnupgPublicKey.isNotEmpty)
              _InfoRow(
                icon: Icons.public,
                label: l10n.gnupgPublicKey,
                value: l10n.gnupgPublicKeyStored,
                onCopy: () => copySecret(
                  context,
                  e.gnupgPublicKey,
                  l10n.gnupgPublicKey,
                ),
              ),
            if (e.gnupgPrivateKey.isNotEmpty)
              _SecretDisplay(
                label: l10n.gnupgPrivateKey,
                value: e.gnupgPrivateKey,
                icon: Icons.lock,
                onCopy: () => copySecret(
                  context,
                  e.gnupgPrivateKey,
                  l10n.gnupgPrivateKey,
                ),
              ),
            if (e.gnupgPassphrase.isNotEmpty)
              _SecretDisplay(
                label: l10n.gnupgPassphrase,
                value: e.gnupgPassphrase,
                icon: Icons.password,
                onCopy: () => copySecret(
                  context,
                  e.gnupgPassphrase,
                  l10n.gnupgPassphrase,
                ),
              ),
          ],

          // Carte bancaire
          if (hasCard) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.cardSection, top: 0),
            _InfoRow(
              icon: Icons.credit_card,
              label: l10n.cardNumber,
              value: e.cardNumber,
              onCopy: () => copySecret(context, e.cardNumber, l10n.cardNumber),
            ),
            if (e.cardName.isNotEmpty)
              _InfoRow(
                icon: Icons.person,
                label: l10n.cardName,
                value: e.cardName,
              ),
            if (e.cardExpirationDate.isNotEmpty)
              _InfoRow(
                icon: Icons.event,
                label: l10n.cardExpiry,
                value: e.cardExpirationDate,
              ),
            if (e.cardCVV.isNotEmpty)
              _InfoRow(icon: Icons.lock, label: l10n.cardCvv, value: e.cardCVV),
            if (e.cardBank.isNotEmpty)
              _InfoRow(
                icon: Icons.account_balance,
                label: l10n.cardBank,
                value: e.cardBank,
              ),
            if (e.cardType.isNotEmpty)
              _InfoRow(
                icon: Icons.credit_card,
                label: l10n.cardType,
                value: e.cardType,
              ),
          ],

          // Identité
          if (hasIdentity) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.identitySection, top: 0),
            if (e.fullName.isNotEmpty)
              _InfoRow(
                icon: Icons.person,
                label: l10n.fullName,
                value: e.fullName,
              ),
            if (e.firstName.isNotEmpty)
              _InfoRow(
                icon: Icons.person,
                label: l10n.firstName,
                value: e.firstName,
              ),
            if (e.lastName.isNotEmpty)
              _InfoRow(
                icon: Icons.person,
                label: l10n.lastName,
                value: e.lastName,
              ),
            if (e.jobTitle.isNotEmpty)
              _InfoRow(
                icon: Icons.work,
                label: l10n.jobTitle,
                value: e.jobTitle,
              ),
            if (e.organization.isNotEmpty)
              _InfoRow(
                icon: Icons.business,
                label: l10n.organization,
                value: e.organization,
              ),
            if (e.cellPhone.isNotEmpty)
              _InfoRow(
                icon: Icons.phone,
                label: l10n.phone,
                value: e.cellPhone,
              ),
            if (e.street.isNotEmpty)
              _InfoRow(icon: Icons.home, label: l10n.address, value: e.street),
            if (e.city.isNotEmpty)
              _InfoRow(
                icon: Icons.location_city,
                label: l10n.city,
                value: e.city,
              ),
            if (e.zipCode.isNotEmpty)
              _InfoRow(
                icon: Icons.location_on,
                label: l10n.zip,
                value: e.zipCode,
              ),
            if (e.country.isNotEmpty)
              _InfoRow(
                icon: Icons.public,
                label: l10n.country,
                value: e.country,
              ),
            if (e.passportNumber.isNotEmpty)
              _InfoRow(
                icon: Icons.travel_explore,
                label: l10n.passportNumber,
                value: e.passportNumber,
                onCopy: () =>
                    copySecret(context, e.passportNumber, l10n.passportNumber),
              ),
            if (e.nationalIdNumber.isNotEmpty)
              _InfoRow(
                icon: Icons.credit_card,
                label: l10n.nationalIdNumber,
                value: e.nationalIdNumber,
                onCopy: () => copySecret(
                  context,
                  e.nationalIdNumber,
                  l10n.nationalIdNumber,
                ),
              ),
          ],

          // Pièces jointes (binaires KDBX) : liste, enregistrement sur
          // disque, ajout/suppression (coffre personnel seulement — une
          // entrée de groupe est en lecture seule ici). La section est
          // visible même vide en mode édition : l'ajout doit être découvable.
          if (e.hasAttachments || !_inGroup) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.attachmentsSection, top: 0),
            for (final attachment in e.attachments)
              _AttachmentRow(
                attachment: attachment,
                onRemove: _inGroup
                    ? null
                    : () => _removeAttachment(attachment.name),
              ),
            if (!_inGroup)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _addAttachment,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(l10n.attachmentAdd),
                ),
              ),
          ],

          // Champs personnalisés
          if (e.customFields.isNotEmpty) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.customFields, top: 0),
            for (final field in e.customFields.entries)
              _InfoRow(
                icon: Icons.label_outline,
                label: field.key,
                value: field.value,
              ),
          ],

          // Notes
          if (e.notes.isNotEmpty) ...[
            const SizedBox(height: 16),
            SectionTitle(l10n.notesField, top: 0),
            Text(e.notes, style: Theme.of(context).textTheme.bodyMedium),
          ],

          // Tags
          if (e.tags.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: e.tags
                  .split(RegExp(r'[,\s]+'))
                  .where((t) => t.isNotEmpty)
                  .map((t) => Chip(label: Text(t)))
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}

/// Ligne de pièce jointe : icône fichier, nom + taille, actions
/// Écrit les octets de la pièce jointe sur disque (sélecteur de
/// l'OS) et signale le résultat par snackbar. Partagé par la ligne de
/// pièce jointe et le visionneur plein écran.
Future<void> _saveAttachment(
  BuildContext context,
  EntryAttachment attachment,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final path = await writeBytesFile(
      attachment.bytes,
      suggestedName: attachment.name,
    );
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          path == null
              ? l10n.attachmentSaveCancelled
              : l10n.attachmentSaved(path),
        ),
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.attachmentSaveError('$e'))),
    );
  }
}

/// Taille maximale d'une pièce jointe texte prévisualisée en app : au-delà,
/// la ligne reste classique (un [SelectableText] de plusieurs Mo rame).
const _maxTextPreviewBytes = 1024 * 1024;

/// « enregistrer sur disque » et « supprimer » (mode groupe : suppression
/// masquée, [onRemove] null). Une pièce jointe image (JPEG/PNG/WebP/GIF,
/// détectée sur les octets) montre une miniature et s'ouvre en visionneur
/// plein écran au clic ; une pièce jointe texte (UTF-8, taille bornée) s'
/// ouvre en visionneur texte sélectionnable — les octets ne quittent jamais
/// l'app.
class _AttachmentRow extends StatelessWidget {
  const _AttachmentRow({required this.attachment, this.onRemove});

  final EntryAttachment attachment;
  final VoidCallback? onRemove;

  /// `true` si l'app peut afficher la pièce jointe comme image (magic bytes).
  bool get _isImage => attachment.isImage;

  /// `true` si l'app peut prévisualiser la pièce jointe comme texte : UTF-8
  /// lisible ([EntryAttachment.isText]) et taille bornée ([_maxTextPreviewBytes]).
  /// La borne est testée en premier : le décodage d'essai ne court que sur
  /// les fichiers ≤ 1 Mo.
  bool get _isText =>
      !_isImage &&
      attachment.bytes.length <= _maxTextPreviewBytes &&
      attachment.isText;

  /// Visionneur image plein écran (dialogue) : zoom/pan, enregistrement,
  /// fermeture.
  void _viewImage(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (context) => _AttachmentImageViewer(attachment: attachment),
    );
  }

  /// Visionneur texte plein écran (dialogue) : défilement, sélection/copie,
  /// enregistrement, fermeture.
  void _viewText(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => _AttachmentTextViewer(attachment: attachment),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final row = Row(
      children: [
        if (_isImage)
          _AttachmentThumbnail(bytes: attachment.bytes)
        else if (_isText)
          Icon(Icons.description_outlined, size: 18, color: scheme.primary)
        else
          Icon(Icons.attach_file, size: 18, color: scheme.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                attachment.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                attachment.humanSize,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.download_outlined, size: 18),
          tooltip: l10n.attachmentSave,
          onPressed: () => _saveAttachment(context, attachment),
        ),
        if (onRemove != null)
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 18),
            tooltip: l10n.attachmentRemove,
            onPressed: onRemove,
          ),
      ],
    );
    if (!_isImage && !_isText) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: row);
    }
    // Pièce jointe prévisualisable : la ligne entière est cliquable (boutons
    // intacts) et ouvre le visionneur ; le tooltip explique le geste sur les
    // plateformes où il s'affiche (long-press mobile, survol bureau).
    return Tooltip(
      message: _isImage ? l10n.attachmentView : l10n.attachmentViewText,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _isImage ? _viewImage(context) : _viewText(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: row,
          ),
        ),
      ),
    );
  }
}

/// Miniature d'une pièce jointe image (décodage en mémoire, `BoxFit.cover`).
///
/// [cacheWidth] limite la taille décodée (et donc la mémoire) à celle de
/// l'affichage ; [errorBuilder] replie sur l'icône trombone si l'octets ne
/// se décodent pas malgré la détection (image tronquée, format exotique).
class _AttachmentThumbnail extends StatelessWidget {
  const _AttachmentThumbnail({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    const size = 44.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.memory(
        bytes,
        width: size,
        height: size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: (size * 2).round(),
        errorBuilder: (context, error, stackTrace) {
          final scheme = Theme.of(context).colorScheme;
          return Container(
            width: size,
            height: size,
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(Icons.attach_file, size: 18, color: scheme.primary),
          );
        },
      ),
    );
  }
}

/// Visionneur plein écran d'une pièce jointe image.
///
/// Les octets restent en mémoire (aucun fichier temporaire, aucune app
/// externe) : `Image.memory` + [InteractiveViewer] (pincer pour zoomer,
/// glisser pour déplacer). Fond noir, barre d'actions en haut à droite
/// (enregistrer, fermer) ; la fermeture est aussi possible par le geste
/// système / le clic hors zone.
class _AttachmentImageViewer extends StatelessWidget {
  const _AttachmentImageViewer({required this.attachment});

  final EntryAttachment attachment;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Center(
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 8,
              child: Image.memory(
                attachment.bytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) => const Icon(
                  Icons.broken_image_outlined,
                  size: 64,
                  color: Colors.white54,
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.download_outlined, color: Colors.white),
                    tooltip: l10n.attachmentSave,
                    onPressed: () => _saveAttachment(context, attachment),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: l10n.close,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Visionneur plein écran d'une pièce jointe texte (UTF-8).
///
/// Même principe que le visionneur image : les octets restent en mémoire
/// (aucun fichier temporaire, aucune app externe). Le texte est
/// **sélectionnable** (copie possible) en chasse fixe ([MonoFont]), sur fond
/// thématique — contrairement au visionneur image, il suit le thème clair/
/// sombre. Seul [EntryAttachment.isText] est garanti vrai ici (vérifié par
/// la ligne avant l'ouverture) : [EntryAttachment.decodedText] est donc non
/// nul et déjà décodé (mémoïsé — pas de re-décodage à chaque rebuild).
class _AttachmentTextViewer extends StatelessWidget {
  const _AttachmentTextViewer({required this.attachment});

  final EntryAttachment attachment;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = attachment.decodedText ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Text(attachment.name, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.download_outlined),
            tooltip: l10n.attachmentSave,
            onPressed: () => _saveAttachment(context, attachment),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: l10n.close,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      body: SafeArea(
        child: Scrollbar(
          thumbVisibility: true,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              text,
              style: MonoFont.style(fontSize: 13, height: 1.4),
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onCopy,
    this.onOpen,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onCopy;

  /// Action « ouvrir » (ex. URL dans le navigateur). `null` = pas de bouton.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          if (onOpen != null)
            IconButton(
              icon: const Icon(Icons.open_in_new, size: 18),
              tooltip: l10n.openInBrowser,
              onPressed: onOpen,
            ),
          if (onCopy != null)
            IconButton(
              icon: const Icon(Icons.copy_outlined, size: 18),
              tooltip: l10n.copy,
              onPressed: onCopy,
            ),
        ],
      ),
    );
  }
}

/// Affichage d'un secret (clé API) : masqué par défaut, bascule afficher/
/// masquer et bouton copier. Similaire au bloc mot de passe mais sans mètre
/// de force.
class _SecretDisplay extends StatefulWidget {
  const _SecretDisplay({
    required this.label,
    required this.value,
    required this.onCopy,
    this.icon = Icons.vpn_key,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;
  final IconData icon;

  @override
  State<_SecretDisplay> createState() => _SecretDisplayState();
}

class _SecretDisplayState extends State<_SecretDisplay> {
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(widget.icon, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  widget.label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SecretText(value: widget.value, visible: _show),
                ),
                IconButton(
                  icon: Icon(
                    _show
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  tooltip: _show ? l10n.hide : l10n.show,
                  onPressed: () => setState(() => _show = !_show),
                ),
                IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: l10n.copy,
                  onPressed: widget.onCopy,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Carte du code TOTP : code courant (monospace, espacé), compte à rebours
/// circulaire et bouton copier. Vérifié toutes les 250 ms, mais ne se
/// rafraîchit que quand la valeur affichée change.
class _TotpCodeCard extends StatefulWidget {
  const _TotpCodeCard({required this.otp, required this.onCopy});

  final OtpAuth otp;
  final ValueChanged<String> onCopy;

  @override
  State<_TotpCodeCard> createState() => _TotpCodeCardState();
}

class _TotpCodeCardState extends State<_TotpCodeCard> {
  late Timer _timer;
  late DateTime _now;
  late int _lastRemaining;
  late String _lastCode;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _lastRemaining = widget.otp.remainingSecondsAt(_now);
    _lastCode = widget.otp.codeAt(_now);
    // Toutes les 250 ms on vérifie, mais on n'appelle `setState` que si la
    // valeur affichée a vraiment changé (le code et le compte à rebours
    // n'évoluent qu'à la seconde / au tour de période) — sinon 4 setState/s
    // pour rien.
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      final remaining = widget.otp.remainingSecondsAt(now);
      final code = widget.otp.codeAt(now);
      if (remaining != _lastRemaining || code != _lastCode) {
        setState(() {
          _now = now;
          _lastRemaining = remaining;
          _lastCode = code;
        });
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final code = widget.otp.codeAt(_now);
    final remaining = widget.otp.remainingSecondsAt(_now);
    final fraction = remaining / widget.otp.period;
    // On espace le code en deux moitiés pour la lisibilité (« 123 456 »).
    final mid = code.length ~/ 2;
    final left = code.substring(0, mid);
    final right = code.length > mid ? code.substring(mid) : '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: CircularProgressIndicator(
                      value: fraction,
                      strokeWidth: 3,
                      backgroundColor: scheme.surfaceContainerHighest,
                      color: scheme.primary,
                    ),
                  ),
                  Text(
                    '$remaining',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [left, right].where((s) => s.isNotEmpty).join(' '),
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 2,
                    ),
                  ),
                  Text(
                    l10n.totpCode,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.copy_outlined),
              tooltip: l10n.copy,
              onPressed: () => widget.onCopy(code),
            ),
          ],
        ),
      ),
    );
  }
}
