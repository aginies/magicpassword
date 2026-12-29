import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../state/vault_controller.dart';
import 'gnupg_file.dart';
import 'mono_font.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/entry_type_filter.dart';
import 'widgets/section_title.dart';
import 'widgets/strength_meter.dart';

/// Écran de création ou modification d'une entrée.
///
/// [entry] null = création ; sinon modification. En création, [draft] permet
/// d'arriver avec un formulaire prérempli (ajout depuis un QR code 2FA, voir
/// `draftFromOtpAuthUri`).
class EntryEditScreen extends StatefulWidget {
  const EntryEditScreen({super.key, this.entry, this.draft})
    : assert(
        entry == null || draft == null,
        'un brouillon ne s\'applique qu\'à la création',
      );

  final Entry? entry;
  final EntryDraft? draft;

  @override
  State<EntryEditScreen> createState() => _EntryEditScreenState();
}

class _EntryEditScreenState extends State<EntryEditScreen> {
  final _formKey = GlobalKey<FormState>();
  late final EntryDraft _draft;

  late EntryType _type;
  final _passwordCtrl = TextEditingController();
  bool _showPassword = false;
  bool _busy = false;

  // Générateur
  bool _showGenOptions = false;
  int _genLength = 20;
  bool _genSymbols = true;
  bool _genUpper = true;
  bool _genDigits = true;
  bool _genLower = true;

  // Champs personnalisés (liste de paires)
  final List<_CustomField> _custom = [];

  // GnuPG : contrôleurs dédiés (l'import depuis fichier écrit dans les
  // champs, `initialValue` ne suffirait pas).
  final _gnupgPubCtrl = TextEditingController();
  final _gnupgPrivCtrl = TextEditingController();
  final _gnupgPassCtrl = TextEditingController();
  final _gnupgUserCtrl = TextEditingController();
  bool _showGnupgPass = false;

  // Passkey : la section n'apparaît que si l'entrée en porte déjà une (au
  // moins un attribut) ou si l'utilisateur demande l'ajout — un passkey
  // n'est pas un « type », c'est un attribut qui accompagne l'entrée.
  bool _showPasskey = false;

  bool get _isEditing => widget.entry != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) {
      _draft = EntryDraft.fromEntry(widget.entry!);
      _passwordCtrl.text = _draft[EntryField.password];
      _gnupgPubCtrl.text = _draft[EntryField.gnupgPublicKey];
      _gnupgPrivCtrl.text = _draft[EntryField.gnupgPrivateKey];
      _gnupgPassCtrl.text = _draft[EntryField.gnupgPassphrase];
      _gnupgUserCtrl.text = _draft[EntryField.username];
      // Type persisté prioritaire, sinon détection par champs (voir
      // `Entry.resolvedType` dans le cœur : même règle que le filtre de la liste).
      _type = widget.entry!.resolvedType;
      _showPasskey = _hasAnyPasskeyField();
      for (final e in _draft.customFields.entries) {
        _custom.add(_CustomField(key: e.key, value: e.value));
      }
    } else {
      // Création : brouillon vierge, ou prérempli (QR 2FA). Le type vient du
      // brouillon s'il en impose un, sinon « web ».
      _draft = widget.draft ?? EntryDraft();
      _passwordCtrl.text = _draft[EntryField.password];
      _gnupgPubCtrl.text = _draft[EntryField.gnupgPublicKey];
      _gnupgPrivCtrl.text = _draft[EntryField.gnupgPrivateKey];
      _gnupgPassCtrl.text = _draft[EntryField.gnupgPassphrase];
      _gnupgUserCtrl.text = _draft[EntryField.username];
      _type =
          EntryType.tryParse(_draft[EntryField.entryType]) ?? EntryType.web;
      _showPasskey = _hasAnyPasskeyField();
    }
  }

  /// `true` si le brouillon porte au moins un attribut de passkey (section
  /// d'édition ouverte d'office pour une entrée qui en a une).
  bool _hasAnyPasskeyField() =>
      _draft[EntryField.passkeyRelyingParty].isNotEmpty ||
      _draft[EntryField.passkeyUsername].isNotEmpty ||
      _draft[EntryField.passkeyCredentialId].isNotEmpty ||
      _draft[EntryField.passkeyUserHandle].isNotEmpty ||
      _draft[EntryField.passkeyPrivateKeyPem].isNotEmpty;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _gnupgPubCtrl.dispose();
    _gnupgPrivCtrl.dispose();
    _gnupgPassCtrl.dispose();
    _gnupgUserCtrl.dispose();
    super.dispose();
  }

  /// Importe une clé GnuPG depuis un fichier (armure ASCII : `gpg --export`,
  /// `gpg --export-secret-keys`, trousseau exporté…). Le contenu est snifé —
  /// l'extension ne préjuge de rien : bloc public → champ clé publique, bloc
  /// secret → champ clé privée, les deux dans un même fichier (export de
  /// trousseau) → les deux champs.
  ///
  /// N'écrase jamais un champ déjà rempli par l'utilisateur (l'import ne
  /// fait que préremplir). MVP : une clé de chaque type par fichier ; la
  /// sélection dans un trousseau multi-clés est prévue en phase 4 du plan
  /// `plan/2026-12-09_gnupg.md`.
  Future<void> _importGnupgFile() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final file = await pickGnupgFile();
    if (file == null) return;
    final List<GnuPGBlock> blocks;
    try {
      blocks = GnuPGArmor.parse(file.content);
    } on FormatException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.gnupgImportError(e.message))),
      );
      return;
    }
    GnuPGBlock? pub;
    GnuPGBlock? priv;
    for (final b in blocks) {
      if (b.kind == GnuPGBlockKind.publicKey && pub == null) pub = b;
      if (b.kind == GnuPGBlockKind.privateKey && priv == null) priv = b;
    }
    if (pub == null && priv == null) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.gnupgImportError('gnuPGArmorNoBlock'))),
      );
      return;
    }
    setState(() {
      // Ne préremplit que les champs vides : jamais d'écrasement.
      if (pub != null && _gnupgPubCtrl.text.trim().isEmpty) {
        _gnupgPubCtrl.text = pub.armor;
        _draft[EntryField.gnupgPublicKey] = pub.armor;
      }
      if (priv != null && _gnupgPrivCtrl.text.trim().isEmpty) {
        _gnupgPrivCtrl.text = priv.armor;
        _draft[EntryField.gnupgPrivateKey] = priv.armor;
      }
      // UID de la clé dans l'en-tête `Comment` (si présent) : préremplit
      // titre et utilisateur, sans écraser ce que l'utilisateur a saisi.
      final uid = (pub ?? priv)!.comment;
      if (uid != null && uid.trim().isNotEmpty) {
        if (_draft[EntryField.title].trim().isEmpty) {
          _draft[EntryField.title] = uid;
        }
        if (_draft[EntryField.username].trim().isEmpty) {
          _draft[EntryField.username] = uid;
          _gnupgUserCtrl.text = uid;
        }
      }
      // Le type doit rester « gnupg » : l'import a une raison d'être ici.
      _type = EntryType.gnupg;
    });
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          pub != null && priv != null
              ? l10n.gnupgImportBoth
              : pub != null
              ? l10n.gnupgImportPublic
              : l10n.gnupgImportPrivate,
        ),
      ),
    );
  }

  Future<void> _generatePassword() async {
    // En édition, générer ÉCRASE le mot de passe existant : on exige une
    // confirmation pour ne pas effacer un mot de passe existant d'un simple
    // clic. (Champ vide ou création : rien à perdre, pas de dialogue.)
    if (_isEditing && _passwordCtrl.text.isNotEmpty) {
      final l10n = AppLocalizations.of(context);
      final ok = await confirmDialog(
        context,
        title: l10n.generateOverwriteTitle,
        content: Text(l10n.generateOverwriteMessage),
        confirmLabel: l10n.generate,
      );
      if (!ok || !mounted) return;
    }
    final gen = PasswordGenerator(
      length: _genLength,
      includeLower: _genLower,
      includeUpper: _genUpper,
      includeDigits: _genDigits,
      includeSymbols: _genSymbols,
    );
    final pw = gen.generate();
    _passwordCtrl.text = pw;
    _draft[EntryField.password] = pw;
    setState(() => _showGenOptions = true);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final vault = context.read<VaultController>();
    if (!vault.isUnlocked) {
      // Le coffre s'est verrouillé (auto-lock) pendant l'édition : on ne peut
      // pas écrire. (Normalement l'écran est déjà détruit au verrouillage.)
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.vaultLocked)));
      }
      return;
    }
    setState(() => _busy = true);
    try {
      // Synchronise les champs personnalisés du draft.
      _draft.customFields = {
        for (final f in _custom)
          if (f.key.trim().isNotEmpty) f.key.trim(): f.value,
      };
      _draft[EntryField.entryType] = _type.toStorage();
      if (_isEditing) {
        await vault.updateEntry(widget.entry!, _draft);
      } else {
        await vault.addEntry(_draft);
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? l10n.edit : l10n.newEntry),
        actions: [
          IconButton(
            icon: Icon(_draft.isFavorite ? Icons.star : Icons.star_border),
            color: _draft.isFavorite ? Colors.amber : scheme.onSurfaceVariant,
            tooltip: l10n.favorite,
            onPressed: () =>
                setState(() => _draft.isFavorite = !_draft.isFavorite),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Type (liste déroulante)
            DropdownButtonFormField<EntryType>(
              initialValue: _type,
              decoration: InputDecoration(
                labelText: l10n.typeField,
                prefixIcon: const Icon(Icons.category),
              ),
              items: EntryType.values.map((t) {
                final (label, icon) = entryTypeMeta(t, l10n);
                return DropdownMenuItem<EntryType>(
                  value: t,
                  child: Row(
                    children: [
                      Icon(icon, size: 18),
                      const SizedBox(width: 8),
                      Text(label),
                    ],
                  ),
                );
              }).toList(),
              onChanged: (t) => setState(() => _type = t ?? EntryType.web),
            ),
            const SizedBox(height: 16),

            // Titre
            TextFormField(
              initialValue: _draft[EntryField.title],
              decoration: InputDecoration(
                labelText: l10n.titleField,
                prefixIcon: const Icon(Icons.title),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? l10n.required : null,
              onChanged: (v) {
                UserActivity.ping();
                _draft[EntryField.title] = v;
              },
            ),
            const SizedBox(height: 12),

            // Champs de connexion (URL, utilisateur, mot de passe) :
            // tous les types sauf carte, identité (pas de mdp pour ceux-là)
            // et clé GnuPG (pas d'URL ni de mot de passe : le secret, c'est
            // la clé privée).
            if (_type != EntryType.card &&
                _type != EntryType.identity &&
                _type != EntryType.gnupg) ...[
              // Pour une clé API, le secret principal est la clé : elle passe
              // avant l'URL et le mot de passe (souvent absent pour un jeton).
              if (_type == EntryType.apiKey) ...[
                _SecretField(
                  label: l10n.apiKey,
                  value: _draft[EntryField.apiKey],
                  icon: Icons.key,
                  onChanged: (v) => _draft[EntryField.apiKey] = v,
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                initialValue: _draft[EntryField.url],
                decoration: InputDecoration(
                  labelText: l10n.urlField,
                  prefixIcon: const Icon(Icons.language),
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.url] = v;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _draft[EntryField.username],
                decoration: InputDecoration(
                  labelText: l10n.usernameField,
                  prefixIcon: const Icon(Icons.person),
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.username] = v;
                },
              ),
              const SizedBox(height: 12),
              // Mot de passe + générateur + mètre
              _PasswordField(
                controller: _passwordCtrl,
                showPassword: _showPassword,
                showOptions: _showGenOptions,
                onToggle: () => setState(() => _showPassword = !_showPassword),
                onChanged: (v) => _draft[EntryField.password] = v,
                generate: _generatePassword,
                length: _genLength,
                onLength: (v) => setState(() => _genLength = v),
                lower: _genLower,
                upper: _genUpper,
                digits: _genDigits,
                symbols: _genSymbols,
                onLower: (v) => setState(() => _genLower = v),
                onUpper: (v) => setState(() => _genUpper = v),
                onDigits: (v) => setState(() => _genDigits = v),
                onSymbols: (v) => setState(() => _genSymbols = v),
              ),
              const SizedBox(height: 12),

              // Clé API optionnelle des autres types (serveur, base de données,
              // web… : un jeton d'accès peut accompagner un mot de passe).
              if (_type != EntryType.apiKey) ...[
                _SecretField(
                  label: l10n.apiKey,
                  value: _draft[EntryField.apiKey],
                  icon: Icons.api,
                  onChanged: (v) => _draft[EntryField.apiKey] = v,
                ),
              ],
            ],
            const SizedBox(height: 16),

            // Clé GnuPG : import depuis fichier (armure ASCII) ou collage
            // manuel. Clé publique + clé privée + phrase secrète (masquée,
            // bascule afficher/masquer), en chasse fixe pour l'armure.
            if (_type == EntryType.gnupg) ...[
              SectionTitle(l10n.gnupgSection),
              OutlinedButton.icon(
                onPressed: _busy ? null : _importGnupgFile,
                icon: const Icon(Icons.file_open_outlined),
                label: Text(l10n.gnupgImportFile),
              ),
              const SizedBox(height: 12),
              // Nom de la clé (UID) : l'import le préremplit depuis l'en-tête
              // `Comment` de l'armure ; reste éditable à la main.
              TextFormField(
                controller: _gnupgUserCtrl,
                decoration: InputDecoration(
                  labelText: l10n.usernameField,
                  prefixIcon: const Icon(Icons.person),
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.username] = v;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _gnupgPubCtrl,
                minLines: 3,
                maxLines: 8,
                style: MonoFont.style(fontSize: 12),
                decoration: InputDecoration(
                  labelText: l10n.gnupgPublicKey,
                  prefixIcon: const Icon(Icons.public),
                  helperText:
                      '-----BEGIN PGP PUBLIC KEY BLOCK-----\n'
                      '… gpg --export > cle.pub.asc',
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.gnupgPublicKey] = v;
                },
              ),
              const SizedBox(height: 12),
              // Clé privée : en clair dans le formulaire (chasse fixe pour
              // l'armure), masquée par défaut à l'écran de détail. Flutter
              // interdit `obscureText` + multiligne — d'où le pas de bascule
              // ici ; la phrase secrète, elle, reste masquée.
              TextFormField(
                controller: _gnupgPrivCtrl,
                minLines: 3,
                maxLines: 8,
                style: MonoFont.style(fontSize: 12),
                decoration: InputDecoration(
                  labelText: l10n.gnupgPrivateKey,
                  prefixIcon: const Icon(Icons.lock),
                  helperText: l10n.gnupgPrivateStored,
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.gnupgPrivateKey] = v;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _gnupgPassCtrl,
                obscureText: !_showGnupgPass,
                decoration: InputDecoration(
                  labelText: l10n.gnupgPassphrase,
                  prefixIcon: const Icon(Icons.password),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showGnupgPass
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                    onPressed: () =>
                        setState(() => _showGnupgPass = !_showGnupgPass),
                  ),
                ),
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.gnupgPassphrase] = v;
                },
              ),
              const SizedBox(height: 8),
              // Avertissement exigé par le plan : la clé privée et sa
              // passphrase voyagent dans le même coffre chiffré.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_outlined,
                    size: 16,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.gnupgSameVaultWarning,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],

            // Carte bancaire
            if (_type == EntryType.card) ...[
              SectionTitle(l10n.cardSection),
              _fieldColumn([
                _field(l10n.cardName, EntryField.cardName),
                _field(l10n.cardNumber, EntryField.cardNumber),
                _field(l10n.cardExpiry, EntryField.cardExpirationDate),
                _field(l10n.cardCvv, EntryField.cardCVV),
                _field(l10n.cardBank, EntryField.cardBank),
                _field(l10n.cardType, EntryField.cardType),
              ]),
            ],

            // Identité
            if (_type == EntryType.identity) ...[
              SectionTitle(l10n.identitySection),
              _fieldColumn([
                _field(l10n.fullName, EntryField.fullName),
                _field(l10n.firstName, EntryField.firstName),
                _field(l10n.lastName, EntryField.lastName),
                _field(l10n.jobTitle, EntryField.jobTitle),
                _field(l10n.organization, EntryField.organization),
                _field(l10n.email, EntryField.email),
                _field(l10n.phone, EntryField.cellPhone),
                _field(l10n.street, EntryField.street),
                _field(l10n.city, EntryField.city),
                _field(l10n.zip, EntryField.zipCode),
                _field(l10n.country, EntryField.country),
                _field(l10n.passportNumber, EntryField.passportNumber),
                _field(l10n.nationalIdNumber, EntryField.nationalIdNumber),
              ]),
            ],

            // 2FA / TOTP : jamais pour une clé GnuPG (le secret, c'est la clé
            // privée), un compte base de données (utilisateur/mot de passe,
            // pas de second facteur TOTP), une identité (document d'état civil,
            // pas de compte à protéger) ni une clé API (le secret est le jeton
            // lui-même, pas de compte à second facteur).
            if (_type != EntryType.gnupg &&
                _type != EntryType.database &&
                _type != EntryType.identity &&
                _type != EntryType.apiKey) ...[
              const SizedBox(height: 16),
              SectionTitle(l10n.totpSection),
              TextFormField(
                initialValue: _draft[EntryField.otpAuth],
                decoration: InputDecoration(
                  labelText: l10n.totpUriField,
                  hintText: 'otpauth://totp/…',
                  prefixIcon: const Icon(Icons.qr_code_2),
                  helperText: l10n.totpUriHint,
                ),
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return null;
                  try {
                    OtpAuth.parse(s);
                    return null;
                  } on FormatException {
                    return l10n.totpUriInvalid;
                  }
                },
                onChanged: (v) {
                  UserActivity.ping();
                  _draft[EntryField.otpAuth] = v;
                },
              ),
            ],

            // Passkey (attributs KPEX_PASSKEY_*, convention KeePassXC) :
            // stockée, copiée (détail) et exportée (KDBX/CSV) — l'app ne
            // l'utilise pas encore comme authentificateur (v1).
            if (_showPasskey) ...[
              const SizedBox(height: 16),
              SectionTitle(l10n.passkeySection),
              _fieldColumn([
                _field(l10n.passkeyRelyingParty, EntryField.passkeyRelyingParty),
                _field(l10n.passkeyUsername, EntryField.passkeyUsername),
                _SecretField(
                  label: l10n.passkeyCredentialId,
                  value: _draft[EntryField.passkeyCredentialId],
                  icon: Icons.badge_outlined,
                  onChanged: (v) =>
                      _draft[EntryField.passkeyCredentialId] = v,
                ),
                _SecretField(
                  label: l10n.passkeyUserHandle,
                  value: _draft[EntryField.passkeyUserHandle],
                  icon: Icons.fingerprint,
                  onChanged: (v) => _draft[EntryField.passkeyUserHandle] = v,
                ),
                // Clé privée PEM : multiligne, masquée par défaut à l'écran
                // de détail. Flutter interdit `obscureText` + multiligne —
                // même arbitrage que la clé privée GnuPG ci-dessus.
                TextFormField(
                  initialValue: _draft[EntryField.passkeyPrivateKeyPem],
                  minLines: 2,
                  maxLines: 6,
                  style: MonoFont.style(fontSize: 12),
                  decoration: InputDecoration(
                    labelText: l10n.passkeyPrivateKey,
                    prefixIcon: const Icon(Icons.lock),
                    helperText: l10n.passkeyPrivateKeyStored,
                  ),
                  onChanged: (v) {
                    UserActivity.ping();
                    _draft[EntryField.passkeyPrivateKeyPem] = v;
                  },
                ),
              ]),
              // Retirer la passkey : vide les cinq champs et referme la
              // section (convention « vide == absent » : à l'enregistrement,
              // les attributs passkey sont supprimés du coffre). Rien n'est
              // écrit avant « Créer/Enregistrer » — pas de confirmation.
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() {
                    _draft[EntryField.passkeyRelyingParty] = '';
                    _draft[EntryField.passkeyUsername] = '';
                    _draft[EntryField.passkeyCredentialId] = '';
                    _draft[EntryField.passkeyUserHandle] = '';
                    _draft[EntryField.passkeyPrivateKeyPem] = '';
                    _showPasskey = false;
                  }),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.passkeyRemove),
                ),
              ),
            ] else ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _showPasskey = true),
                  icon: const Icon(Icons.add),
                  label: Text(l10n.passkeyAdd),
                ),
              ),
            ],

            // Champs personnalisés
            const SizedBox(height: 16),
            SectionTitle(l10n.customFields),
            for (var i = 0; i < _custom.length; i++)
              _CustomFieldRow(
                field: _custom[i],
                onChanged: (k, v) => setState(() {
                  _custom[i] = _CustomField(key: k, value: v);
                }),
                onRemove: () => setState(() => _custom.removeAt(i)),
              ),
            TextButton.icon(
              onPressed: () => setState(() => _custom.add(_CustomField())),
              icon: const Icon(Icons.add),
              label: Text(l10n.addField),
            ),

            // Tags
            const SizedBox(height: 8),
            TextFormField(
              initialValue: _draft[EntryField.tags],
              decoration: InputDecoration(
                labelText: l10n.tagsField,
                prefixIcon: const Icon(Icons.local_offer_outlined),
              ),
              onChanged: (v) {
                UserActivity.ping();
                _draft[EntryField.tags] = v;
              },
            ),
            const SizedBox(height: 12),

            // Notes
            TextFormField(
              initialValue: _draft[EntryField.notes],
              maxLines: 4,
              decoration: InputDecoration(
                labelText: l10n.notesField,
                prefixIcon: const Icon(Icons.notes),
              ),
              onChanged: (v) {
                UserActivity.ping();
                _draft[EntryField.notes] = v;
              },
            ),
            const SizedBox(height: 24),

            // Enregistrer
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _save,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save),
                label: Text(_isEditing ? l10n.save : l10n.create),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  /// Champ texte du formulaire, lié au brouillon via la table `EntryField` :
  /// une ligne par champ, plus de getter/setter à recâbler à la main quand un
  /// champ est ajouté au modèle.
  Widget _field(String label, EntryField field) {
    return TextFormField(
      initialValue: _draft[field],
      decoration: InputDecoration(labelText: label),
      onChanged: (v) {
        UserActivity.ping();
        _draft[field] = v;
      },
    );
  }

  Widget _fieldColumn(List<Widget> fields) {
    return Column(
      children: [
        for (final f in fields) ...[f, const SizedBox(height: 12)],
      ],
    );
  }
}

class _CustomField {
  _CustomField({this.key = '', this.value = ''});
  String key;
  String value;
}

class _CustomFieldRow extends StatelessWidget {
  const _CustomFieldRow({
    required this.field,
    required this.onChanged,
    required this.onRemove,
  });

  final _CustomField field;
  final void Function(String key, String value) onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: TextFormField(
            initialValue: field.key,
            decoration: InputDecoration(labelText: l10n.fieldName),
            onChanged: (v) {
              UserActivity.ping();
              onChanged(v, field.value);
            },
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: TextFormField(
            initialValue: field.value,
            decoration: InputDecoration(labelText: l10n.fieldValue),
            onChanged: (v) {
              UserActivity.ping();
              onChanged(field.key, v);
            },
          ),
        ),
        IconButton(icon: const Icon(Icons.delete_outline), onPressed: onRemove),
      ],
    );
  }
}

/// Champ mot de passe avec générateur et mètre de force.
class _PasswordField extends StatelessWidget {
  const _PasswordField({
    required this.controller,
    required this.showPassword,
    required this.showOptions,
    required this.onToggle,
    required this.onChanged,
    required this.generate,
    required this.length,
    required this.onLength,
    required this.lower,
    required this.upper,
    required this.digits,
    required this.symbols,
    required this.onLower,
    required this.onUpper,
    required this.onDigits,
    required this.onSymbols,
  });

  final TextEditingController controller;
  final bool showPassword;
  final bool showOptions;
  final VoidCallback onToggle;
  final ValueChanged<String> onChanged;
  final VoidCallback generate;
  final int length;
  final ValueChanged<int> onLength;
  final bool lower;
  final bool upper;
  final bool digits;
  final bool symbols;
  final ValueChanged<bool> onLower;
  final ValueChanged<bool> onUpper;
  final ValueChanged<bool> onDigits;
  final ValueChanged<bool> onSymbols;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: controller,
                    obscureText: !showPassword,
                    decoration: InputDecoration(
                      labelText: l10n.passwordField,
                      prefixIcon: const Icon(Icons.vpn_key),
                    ),
                    onChanged: (v) {
                      UserActivity.ping();
                      onChanged(v);
                    },
                  ),
                ),
                IconButton(
                  icon: Icon(
                    showPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: onToggle,
                ),
                IconButton(
                  icon: const Icon(Icons.auto_awesome),
                  tooltip: l10n.generate,
                  onPressed: generate,
                ),
              ],
            ),
            StrengthMeterWidget(password: controller.text),
            // Options de génération : masquées tant qu'on n'a pas cliqué
            // sur « Générer ».
            if (showOptions) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: length.toDouble(),
                      min: 8,
                      max: 64,
                      divisions: 56,
                      label: '$length',
                      onChanged: (v) => onLength(v.round()),
                    ),
                  ),
                  Text(
                    l10n.chars(length),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
              Wrap(
                spacing: 12,
                children: [
                  _Check(l10n.genLower, lower, onLower),
                  _Check(l10n.genUpper, upper, onUpper),
                  _Check(l10n.genDigits, digits, onDigits),
                  _Check(l10n.genSymbols, symbols, onSymbols),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(this.label, this.value, this.onChanged);
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return CheckboxListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: Theme.of(context).textTheme.labelMedium),
      value: value,
      onChanged: (v) => onChanged(v ?? value),
      controlAffinity: ListTileControlAffinity.leading,
    );
  }
}

/// Champ secret (clé API) : masqué par défaut, avec bascule afficher/masquer.
///
/// Similaire au mot de passe mais sans générateur ni mètre de force — une clé
/// API est un secret libre, pas un mot de passe à évaluer.
class _SecretField extends StatefulWidget {
  const _SecretField({
    required this.label,
    required this.value,
    required this.onChanged,
    this.icon = Icons.vpn_key,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final IconData icon;

  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  bool _show = false;
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.value);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _ctrl,
      obscureText: !_show,
      decoration: InputDecoration(
        labelText: widget.label,
        prefixIcon: Icon(widget.icon),
        suffixIcon: IconButton(
          icon: Icon(
            _show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
          onPressed: () => setState(() => _show = !_show),
        ),
      ),
      onChanged: (v) {
        UserActivity.ping();
        widget.onChanged(v);
      },
    );
  }
}
