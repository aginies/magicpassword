import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../state/vault_controller.dart';
import 'csv_import.dart';

/// Import des mots de passe exportés par un navigateur (CSV).
///
/// Trois étapes dans un seul écran : choisir le fichier → relire le
/// récapitulatif (ajouts / doublons / conflits, chaque ligne décochable) →
/// écrire dans le coffre. Le fichier n'est jamais envoyé sur le réseau, et rien
/// n'est écrit avant validation.
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key, this.picker});

  /// Sélecteur de fichier (les tests injectent un CSV en mémoire).
  final CsvFilePicker? picker;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final _groupCtrl = TextEditingController();

  CsvFile? _file;
  CsvImportResult? _result;
  ImportPlan? _plan;
  String? _error;
  bool _busy = false;

  /// Lignes cochées : indices dans [ImportPlan.items].
  final Set<int> _selected = <int>{};

  @override
  void initState() {
    super.initState();
    // Le libellé par défaut dépend de la locale : rempli au premier build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _groupCtrl.text.isEmpty) {
        _groupCtrl.text = _defaultGroupName(AppLocalizations.of(context));
      }
    });
  }

  @override
  void dispose() {
    _groupCtrl.dispose();
    super.dispose();
  }

  static String _defaultGroupName(AppLocalizations l10n) {
    final now = DateTime.now().toIso8601String().substring(0, 10);
    return l10n.importGroupDefault(now);
  }

  Future<void> _chooseFile() async {
    final l10n = AppLocalizations.of(context);
    final picker = widget.picker ?? pickCsvFile;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final file = await picker();
      if (file == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (!mounted) return;
      final vault = context.read<VaultController>();
      final result = parsePasswordCsv(file.content);
      final plan = planImport(
        existing: vault.allEntries,
        incoming: result.entries,
      );
      setState(() {
        _file = file;
        _result = result;
        _plan = plan;
        _busy = false;
        // Par défaut : ajouts seulement. Les conflits sont à cocher à la main.
        _selected
          ..clear()
          ..addAll(
            plan.items.indexed
                .where((e) => e.$2.action == ImportAction.add)
                .map((e) => e.$1),
          );
      });
    } on CsvFormatException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.importError(e.message);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.importError('$e');
        });
      }
    }
  }

  Future<void> _import() async {
    final plan = _plan;
    if (plan == null || _selected.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    final entries = <ImportedEntry>[
      for (final index in _selected.toList()..sort())
        plan.items[index].entry,
    ];
    final groupName = _groupCtrl.text.trim();
    setState(() => _busy = true);
    try {
      final count = await vault.importEntries(
        entries,
        groupName: groupName.isEmpty ? null : groupName,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.importDone(count))));
      // `canPop` : l'écran peut être la route racine (tests, deep link).
      if (Navigator.of(context).canPop()) Navigator.of(context).pop(count);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = l10n.importError('$e');
        });
      }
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
      appBar: AppBar(title: Text(l10n.importTitle)),
      body: plan == null || _result == null
          ? _buildIntro(context, l10n)
          : _buildReview(context, l10n, _result!, plan),
      bottomNavigationBar: plan == null || _result == null
          ? null
          : _buildBottomBar(context, l10n, plan),
    );
  }

  // -----------------------------------------------------------------
  // Étape 1 : choisir un fichier
  // -----------------------------------------------------------------

  Widget _buildIntro(BuildContext context, AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.shield_outlined, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.importData,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(l10n.importIntro),
                const SizedBox(height: 12),
                Text(
                  l10n.importHowTo,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _ErrorCard(message: _error!),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy ? null : _chooseFile,
          icon: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.file_open_outlined),
          label: Text(l10n.importChooseFile),
        ),
      ],
    );
  }

  // -----------------------------------------------------------------
  // Étape 2 : relire et cocher
  // -----------------------------------------------------------------

  Widget _buildReview(
    BuildContext context,
    AppLocalizations l10n,
    CsvImportResult result,
    ImportPlan plan,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.importFileSummary(_file?.name ?? '', result.total),
                    style: Theme.of(context).textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${l10n.format} : ${_formatLabel(l10n, result.format)}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      _CountChip(
                        label: l10n.importAdd(plan.addCount),
                        color: scheme.primary,
                      ),
                      if (plan.conflictCount > 0)
                        _CountChip(
                          label: l10n.importConflict(plan.conflictCount),
                          color: scheme.error,
                        ),
                      if (plan.duplicateCount > 0)
                        _CountChip(
                          label: l10n.importDuplicate(plan.duplicateCount),
                          color: scheme.onSurfaceVariant,
                        ),
                      if (result.skipped > 0)
                        _CountChip(
                          label: l10n.importSkipped(result.skipped),
                          color: scheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                  if (result.skipped > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      l10n.importSkippedHint,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (plan.conflictCount > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      l10n.importConflictHint,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            onChanged: (_) => UserActivity.ping(),
            controller: _groupCtrl,
            decoration: InputDecoration(
              labelText: l10n.importTargetGroup,
              prefixIcon: const Icon(Icons.folder_outlined),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _ErrorCard(message: _error!),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            itemCount: plan.items.length,
            itemBuilder: (context, index) {
              final item = plan.items[index];
              return _PlanTile(
                item: item,
                selected: _selected.contains(index),
                onChanged: item.action == ImportAction.duplicate
                    ? null
                    : (v) => setState(() {
                        if (v ?? false) {
                          _selected.add(index);
                        } else {
                          _selected.remove(index);
                        }
                      }),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildBottomBar(
    BuildContext context,
    AppLocalizations l10n,
    ImportPlan plan,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final selectable = _selectableIndexes;
    final allSelected =
        selectable.isNotEmpty && _selected.length == selectable.length;
    // Deux lignes plutôt qu'une : sur un écran étroit (téléphone), une seule
    // ligne de quatre boutons débordait.
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.importSelected(_selected.length),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : _toggleAll,
                  child: Text(
                    allSelected ? l10n.cancel : l10n.importSelectAll,
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: _busy ? null : _chooseFile,
                    icon: const Icon(Icons.file_open_outlined, size: 18),
                    label: Text(
                      l10n.importChangeFile,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy || _selected.isEmpty ? null : _import,
                  child: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.importAction(_selected.length)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Libellé traduit d'un format d'export.
  static String _formatLabel(AppLocalizations l10n, PasswordCsvFormat format) {
    return switch (format) {
      PasswordCsvFormat.chrome => 'Chrome / Edge / Brave',
      PasswordCsvFormat.firefox => 'Firefox',
      PasswordCsvFormat.safari => 'Safari',
      PasswordCsvFormat.bitwarden => 'Bitwarden',
      PasswordCsvFormat.keepass => 'KeePass',
      PasswordCsvFormat.generic => l10n.importFormatGeneric,
    };
  }
}

/// Une ligne du plan d'import, avec sa case à cocher et son état.
class _PlanTile extends StatelessWidget {
  const _PlanTile({
    required this.item,
    required this.selected,
    required this.onChanged,
  });

  final ImportPlanItem item;
  final bool selected;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final entry = item.entry;
    final subtitle = <String>[
      if (entry.url.isNotEmpty) entry.url,
      if (entry.username.isNotEmpty) entry.username,
    ].join(' · ');

    final (IconData icon, Color color, String? badge) = switch (item.action) {
      ImportAction.add => (Icons.add_circle_outline, scheme.primary, null),
      ImportAction.duplicate => (
        Icons.content_copy_outlined,
        scheme.onSurfaceVariant,
        l10n.importDuplicate(1),
      ),
      ImportAction.conflict => (
        Icons.warning_amber_outlined,
        scheme.error,
        l10n.importConflict(1),
      ),
    };

    return CheckboxListTile(
      value: selected,
      onChanged: onChanged,
      secondary: Icon(icon, color: color),
      title: Text(
        entry.title.isEmpty ? entry.url : entry.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        badge == null ? subtitle : '$badge · $subtitle',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: item.action == ImportAction.conflict
              ? scheme.error
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
