import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../lock/user_activity.dart';

/// Dialogue « une seule ligne à saisir » → renvoie la valeur saisie, ou `null`.
///
/// Sœur de [confirmDialog] pour le cas « oui/non » : ici la boîte ne demande
/// pas une décision mais un texte (nom de groupe, adresse e-mail…). Annuler,
/// fermer au revers ou tapper dehors renvoie `null` — `null` veut dire
/// « l'utilisateur a renoncé », jamais « il a validé une chaîne vide » : le
/// bouton de validation reste désactivé tant que le champ est vide après trim.
///
/// [keyboardType] et [textCapitalization] diffèrent d'un appelant à l'autre
/// selon la valeur attendue (un e-mail vs un nom) : sans ces deux paramètres,
/// chaque appelant redéfinirait son propre widget.
///
/// Un `ping` d'activité est émis à chaque frappe : taper dans un champ ne doit
/// pas laisser l'écran verrouiller pendant la saisie.
Future<String?> textInputDialog(
  BuildContext context, {
  required String title,
  required String label,
  required String hint,
  required String confirmLabel,
  TextInputType? keyboardType,
  TextCapitalization textCapitalization = TextCapitalization.none,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextInputDialog(
      title: title,
      label: label,
      hint: hint,
      confirmLabel: confirmLabel,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
    ),
  );
}

/// Le `controller` est possédé par l'État, pas par [textInputDialog] : la boîte
/// continue de s'animer vers la sortie après le `pop`, et un controller libéré
/// par l'appelant pendant cette transition lèverait. Le `dispose()` d'ici
/// arrive quand Flutter démonte réellement le widget.
class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.label,
    required this.hint,
    required this.confirmLabel,
    required this.keyboardType,
    required this.textCapitalization,
  });

  final String title;
  final String label;
  final String hint;
  final String confirmLabel;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value = _controller.text.trim();
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: widget.keyboardType,
            textCapitalization: widget.textCapitalization,
            decoration: InputDecoration(labelText: widget.label),
            onChanged: (_) {
              UserActivity.ping();
              // Le bouton se réactive dès que la valeur devient non vide : sans
              // ce rebuild, il resterait désactivé jusqu'à la validation.
              setState(() {});
            },
            onSubmitted: (_) {
              if (value.isNotEmpty) Navigator.pop(context, value);
            },
          ),
          const SizedBox(height: 12),
          Text(widget.hint, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: value.isEmpty ? null : () => Navigator.pop(context, value),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}