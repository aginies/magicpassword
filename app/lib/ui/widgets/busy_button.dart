import 'package:material_ui/material_ui.dart';

/// [FilledButton] dont le libellé cède la place à un indicateur tant que
/// [busy] est vrai.
///
/// Le bouton est désactivé pendant ce temps : sans quoi un double clic sur
/// « Connecter » ou « Importer » relançait une requête déjà en cours.
class BusyFilledButton extends StatelessWidget {
  const BusyFilledButton({
    super.key,
    required this.busy,
    required this.label,
    required this.onPressed,
    this.style,
  });

  final bool busy;
  final String label;
  final VoidCallback? onPressed;
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: style,
      onPressed: busy ? null : onPressed,
      child: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(label),
    );
  }
}
