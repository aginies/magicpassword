import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/vault_controller.dart';
import 'widgets/entry_type_filter.dart';
import 'widgets/section_title.dart';
import 'widgets/strength_meter.dart';

/// Écran de création ou modification d'une entrée.
///
/// [entry] null = création ; sinon modification.
class EntryEditScreen extends StatefulWidget {
  const EntryEditScreen({super.key, this.entry});

  final Entry? entry;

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

  bool get _isEditing => widget.entry != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) {
      _draft = EntryDraft.fromEntry(widget.entry!);
      _passwordCtrl.text = _draft.password;
      // Type persisté prioritaire, sinon détection par champs (voir
      // `Entry.resolvedType` dans le cœur : même règle que le filtre de la liste).
      _type = widget.entry!.resolvedType;
      for (final e in _draft.customFields.entries) {
        _custom.add(_CustomField(key: e.key, value: e.value));
      }
    } else {
      _draft = EntryDraft();
      _type = EntryType.web;
    }
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  void _generatePassword() {
    final gen = PasswordGenerator(
      length: _genLength,
      includeLower: _genLower,
      includeUpper: _genUpper,
      includeDigits: _genDigits,
      includeSymbols: _genSymbols,
    );
    final pw = gen.generate();
    _passwordCtrl.text = pw;
    _draft.password = pw;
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
      _draft.entryType = _type.toStorage();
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
              initialValue: _draft.title,
              decoration: InputDecoration(
                labelText: l10n.titleField,
                prefixIcon: const Icon(Icons.title),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? l10n.required : null,
              onChanged: (v) => _draft.title = v,
            ),
            const SizedBox(height: 12),

            // Champs de connexion (URL, utilisateur, mot de passe) :
            // tous les types sauf carte et identité (pas de mdp pour ceux-là).
            if (_type != EntryType.card && _type != EntryType.identity) ...[
              // Pour une clé API, le secret principal est la clé : elle passe
              // avant l'URL et le mot de passe (souvent absent pour un jeton).
              if (_type == EntryType.apiKey) ...[
                _SecretField(
                  label: l10n.apiKey,
                  value: _draft.apiKey,
                  icon: Icons.key,
                  onChanged: (v) => _draft.apiKey = v,
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                initialValue: _draft.url,
                decoration: InputDecoration(
                  labelText: l10n.urlField,
                  prefixIcon: const Icon(Icons.language),
                ),
                onChanged: (v) => _draft.url = v,
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _draft.username,
                decoration: InputDecoration(
                  labelText: l10n.usernameField,
                  prefixIcon: const Icon(Icons.person),
                ),
                onChanged: (v) => _draft.username = v,
              ),
              const SizedBox(height: 12),
              // Mot de passe + générateur + mètre
              _PasswordField(
                controller: _passwordCtrl,
                showPassword: _showPassword,
                showOptions: _showGenOptions,
                onToggle: () => setState(() => _showPassword = !_showPassword),
                onChanged: (v) => _draft.password = v,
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
                  value: _draft.apiKey,
                  icon: Icons.api,
                  onChanged: (v) => _draft.apiKey = v,
                ),
              ],
            ],
            const SizedBox(height: 16),

            // Carte bancaire
            if (_type == EntryType.card) ...[
              SectionTitle(l10n.cardSection),
              _fieldColumn([
                _field(
                  l10n.cardName,
                  _draft.cardName,
                  (v) => _draft.cardName = v,
                ),
                _field(
                  l10n.cardNumber,
                  _draft.cardNumber,
                  (v) => _draft.cardNumber = v,
                ),
                _field(
                  l10n.cardExpiry,
                  _draft.cardExpirationDate,
                  (v) => _draft.cardExpirationDate = v,
                ),
                _field(l10n.cardCvv, _draft.cardCVV, (v) => _draft.cardCVV = v),
                _field(
                  l10n.cardBank,
                  _draft.cardBank,
                  (v) => _draft.cardBank = v,
                ),
                _field(
                  l10n.cardType,
                  _draft.cardType,
                  (v) => _draft.cardType = v,
                ),
              ]),
            ],

            // Identité
            if (_type == EntryType.identity) ...[
              SectionTitle(l10n.identitySection),
              _fieldColumn([
                _field(
                  l10n.fullName,
                  _draft.fullName,
                  (v) => _draft.fullName = v,
                ),
                _field(
                  l10n.firstName,
                  _draft.firstName,
                  (v) => _draft.firstName = v,
                ),
                _field(
                  l10n.lastName,
                  _draft.lastName,
                  (v) => _draft.lastName = v,
                ),
                _field(
                  l10n.jobTitle,
                  _draft.jobTitle,
                  (v) => _draft.jobTitle = v,
                ),
                _field(
                  l10n.organization,
                  _draft.organization,
                  (v) => _draft.organization = v,
                ),
                _field(l10n.email, _draft.email, (v) => _draft.email = v),
                _field(
                  l10n.phone,
                  _draft.cellPhone,
                  (v) => _draft.cellPhone = v,
                ),
                _field(l10n.street, _draft.street, (v) => _draft.street = v),
                _field(l10n.city, _draft.city, (v) => _draft.city = v),
                _field(l10n.zip, _draft.zipCode, (v) => _draft.zipCode = v),
                _field(l10n.country, _draft.country, (v) => _draft.country = v),
                _field(
                  l10n.passportNumber,
                  _draft.passportNumber,
                  (v) => _draft.passportNumber = v,
                ),
                _field(
                  l10n.nationalIdNumber,
                  _draft.nationalIdNumber,
                  (v) => _draft.nationalIdNumber = v,
                ),
              ]),
            ],

            // 2FA / TOTP
            const SizedBox(height: 16),
            SectionTitle(l10n.totpSection),
            TextFormField(
              initialValue: _draft.otpAuth,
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
              onChanged: (v) => _draft.otpAuth = v,
            ),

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
              initialValue: _draft.tags,
              decoration: InputDecoration(
                labelText: l10n.tagsField,
                prefixIcon: const Icon(Icons.local_offer_outlined),
              ),
              onChanged: (v) => _draft.tags = v,
            ),
            const SizedBox(height: 12),

            // Notes
            TextFormField(
              initialValue: _draft.notes,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: l10n.notesField,
                prefixIcon: const Icon(Icons.notes),
              ),
              onChanged: (v) => _draft.notes = v,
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

  Widget _field(String label, String value, ValueChanged<String> onChanged) {
    return TextFormField(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      onChanged: onChanged,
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
            onChanged: (v) => onChanged(v, field.value),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: TextFormField(
            initialValue: field.value,
            decoration: InputDecoration(labelText: l10n.fieldValue),
            onChanged: (v) => onChanged(field.key, v),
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
                    onChanged: onChanged,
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
      onChanged: widget.onChanged,
    );
  }
}
