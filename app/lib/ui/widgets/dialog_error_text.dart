import 'package:material_ui/material_ui.dart';

/// Message d'erreur d'un dialogue, en rouge du thème.
///
/// N'affiche rien quand [error] est nul : les dialogues de sync l'empilent
/// dans une [Column] sans tester eux-mêmes si une erreur est survenue.
class DialogErrorText extends StatelessWidget {
  const DialogErrorText(this.error, {super.key});

  final String? error;

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    if (error == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        error,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}
