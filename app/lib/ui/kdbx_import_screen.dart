import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../state/vault_controller.dart';
import 'kdbx_file.dart';

/// Import d'un fichier KDBX (export KeePassXC/KeePass, ou coffre
/// MagicPassword `.kdbx` d'une autre machine).
///
/// Trois étapes dans un seul écran : choisir le fichier → saisir le mot de
/// passe → relire le récapitulatif (ajouts / doublons / conflits, chaque
/// ligne décochable) → écrire dans le coffre. Le fichier n'est jamais envoyé
/// sur le réseau, et rien n'est écrit avant validation.
///
/// L'écriture est **sans perte** ([VaultController.importKdbxEntries]) :
/// champs typés (carte, identité, GnuPG, passkey), champs personnalisés et
/// favori sont conservés — contrairement au chemin CSV.
class KdbxImportScreen extends StatefulWidget {
  const KdbxImportScreen({super.key, this.picker});

  /// Sélecteur de fichier (les tests injectent des octets en mémoire).
  final KdbxFilePicker? picker;

  @override
  State<KdbxImportScreen> createState() => _KdbxImportScreenState();
}

class _KdbxImportScreenState extends State<KdbxImportScreen> {
  final _groupCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();

  KdbxFileBytes? _file;
  KdbxImportFile? _imported;
  ImportPlan? _plan;
  String? _error;
  bool _busy = false;
  bool _passwordWrong = false;

  /// Lignes cochées : indices dans [ImportPlan.items].
  final Set<int> _selected = <int>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _groupCtrl.text.isEmpty) {
        final now = DateTime.now().toIso8601String().substring(0, 10);
        _groupCtrl.text = AppLocalizations.of(context).importGroupDefault(now);
      }
    });
  }

  @override
  void dispose() {
    _groupCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _chooseFile() async {
    final picker = widget.picker ?? pickKdbxFile;
    setState(() {
      _busy = true;
      _error = null;
    });
    final file = await picker();
    if (!mounted) return;
    if (file == null) {
      setState(() => _busy = false);
      return;
    }
    setState(() {
      _file = file;
      _imported = null;
      _plan = null;
      _busy = false;
      _passwordWrong = false;
    });
  }

  Future<void> _parse() async {
    final l10n = AppLocalizations.of(context);
    final file = _file;
    final password = _passwordCtrl.text;
    if (file == null || password.isEmpty) return;
    final vault = context.read<VaultController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Le KDF Argon2 d'un KDBX standard prend ~1 s : le voile « occupé »
      // (_busy) couvre l'attente, comme pour le déblocage du coffre.
      final imported = await parseKdbxForImport(file.bytes, password);
      final plan = planImport(
        existing: vault.allEntries,
        incoming: imported.entries.map((e) => e.toImportedEntry()),
      );
      if (!mounted) return;
      // Le fichier est lu : le mot de passe du fichier source ne doit pas
      // traîner dans le champ (arbre de widgets / mémoire). En cas
      // d'échec on le laisse pour faciliter la nouvelle saisie.
      _passwordCtrl.clear();
      setState(() {
        _imported = imported;
        _plan = plan;
        _busy = false;
        _passwordWrong = false;
        // Par défaut : ajouts seulement (comme l'import CSV).
        _selected
          ..clear()
          ..addAll(
            plan.items.indexed
                .where((e) => e.$2.action == ImportAction.add)
                .map((e) => e.$1),
          );
      });
    } on KdbxImportException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _passwordWrong = e.wrongPassword;
        _error = e.wrongPassword
            ? l10n.kdbxImportWrongPassword
            : l10n.kdbxImportError(e.message);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.kdbxImportError('$e');
      });
    }
  }

  Future<void> _import() async {
    final plan = _plan;
    if (plan == null || _selected.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    // Les indices cochés pointent vers les items du plan ; [planImport]
    // émet exactement un item par entrée entrante, dans l'ordre : l'item i
    // correspond à _imported!.entries[i]. Le passage par matchKey était
    // faux : deux entrées sans URL ni utilisateur (clé vide : GnuPG, clé
    // API, identité…) ou de même hôte+utilisateur entraient en collision
    // et la mauvaise entrée était importée (ou des entrées perdues).
    final imported = _imported!.entries;
    final selected = <KdbxImportEntry>[
      for (final index in _selected.toList()..sort())
        if (index < imported.length) imported[index],
    ];
    final groupName = _groupCtrl.text.trim();
    setState(() => _busy = true);
    try {
      final count = await vault.importKdbxEntries(
        selected,
        groupName: groupName.isEmpty ? null : groupName,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.importDone(count))));
      if (Navigator.of(context).canPop()) Navigator.of(context).pop(count);
    } on AttachmentLimitException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.kdbxImportVaultLimit(
          humanBytes(e.size),
          humanBytes(e.limit),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.kdbxImportError('$e');
      });
    }
  }

  List<int> get _selectableIndexes {
    final plan = _plan;
    if (plan == null) return const <int>[];
    return [
      for (var i = 0; i < plan.items.length; i++)
        if (plan.items[i].action != ImportAction.duplicate) i,
    ];
  }

  void _toggleAll() {
    final selectable = _selectableIndexes;
    setState(() {
      if (_selected.length == selectable.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(selectable);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.kdbxImportTitle)),
      body: plan == null || _imported == null
          ? _buildIntro(context, l10n)
          : _buildReview(context, l10n, plan),
      bottomNavigationBar: plan == null || _imported == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: _busy || _selected.isEmpty ? null : _import,
                  icon: const Icon(Icons.file_download_outlined),
                  label: Text(l10n.importAction(_selected.length)),
                ),
              ),
            ),
    );
  }

  Widget _buildIntro(BuildContext context, AppLocalizations l10n) {
    final file = _file;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.kdbxImportHint),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: _busy ? null : _chooseFile,
          icon: const Icon(Icons.file_open_outlined),
          label: Text(
            file == null ? l10n.kdbxImportPick : l10n.kdbxImportChangeFile,
          ),
        ),
        if (file != null) ...[
          const SizedBox(height: 8),
          Text(file.name, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordCtrl,
            obscureText: true,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: l10n.kdbxImportPassword,
              errorText: _passwordWrong ? l10n.kdbxImportWrongPassword : null,
            ),
            // setState : le bouton « Lire le fichier » est désactivé tant
            // que le champ est vide — sans rebuild, le tap ne ferait rien.
            onChanged: (_) {
              UserActivity.ping();
              setState(() {});
            },
            onSubmitted: (_) => _busy ? null : _parse(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy || _passwordCtrl.text.isEmpty ? null : _parse,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l10n.kdbxImportParse),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }

  Widget _buildReview(
    BuildContext context,
    AppLocalizations l10n,
    ImportPlan plan,
  ) {
    final imported = _imported!;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.kdbxImportSummary(
                  imported.name,
                  plan.addCount,
                  plan.duplicateCount,
                  plan.conflictCount,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _groupCtrl,
                decoration: InputDecoration(labelText: l10n.importTargetGroup),
                onChanged: (_) => UserActivity.ping(),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy ? null : _toggleAll,
                  child: Text(l10n.importSelectAll),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: plan.items.length,
            itemBuilder: (context, i) {
              final item = plan.items[i];
              final selectable = item.action != ImportAction.duplicate;
              final entry = item.entry;
              final subtitle = [
                if (entry.url.isNotEmpty) entry.url,
                if (entry.username.isNotEmpty) entry.username,
              ].join(' · ');
              return CheckboxListTile(
                value: selectable && _selected.contains(i),
                onChanged: selectable && !_busy
                    ? (v) => setState(
                        () => v == true ? _selected.add(i) : _selected.remove(i),
                      )
                    : null,
                title: Text(
                  entry.title.isEmpty ? entry.url : entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  switch (item.action) {
                    ImportAction.add => subtitle,
                    ImportAction.duplicate =>
                      '${l10n.importDuplicate(1)} · $subtitle',
                    ImportAction.conflict =>
                      '${l10n.importConflict(1)} · $subtitle',
                  },
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            },
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}