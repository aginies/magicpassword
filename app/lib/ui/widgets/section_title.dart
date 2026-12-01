import 'package:material_ui/material_ui.dart';

/// Titre de section (petit, gras) au-dessus d'un bloc de contenu.
///
/// Regroupe les anciens widgets privés quasi identiques `_SectionTitle`
/// (entry_detail, about), `_Section` (entry_edit) et `_StepTitle` (share).
/// [bottom] et [top] conservent le padding exact de chaque usage d'origine.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.bottom = 8, this.top = 4});

  final String text;
  final double bottom;
  final double top;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottom, top: top),
      child: Text(
        text,
        style: Theme.of(context)
            .textTheme
            .titleSmall
            ?.copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}
