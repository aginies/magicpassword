import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import '../../l10n/app_localizations.dart';

/// Mètre de robustesse de mot de passe : 5 segments colorés + libellé.
class StrengthMeterWidget extends StatelessWidget {
  const StrengthMeterWidget({
    super.key,
    required this.password,
    this.userInputs = const [],
    this.visible = true,
  });

  final String password;
  final List<String> userInputs;
  final bool visible;

  static const _colors = [
    Color(0xFFE53935), // rouge
    Color(0xFFFB8C00), // orange
    Color(0xFFFDD835), // jaune
    Color(0xFF8BC34A), // vert clair
    Color(0xFF43A047), // vert
  ];

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final result = StrengthMeter.shared.evaluate(
      password,
      userInputs: userInputs,
    );
    final level = result.level;
    final color = _colors[level.index];
    // Le cœur expose un libellé FR (level.label) ; une app localisée utilise
    // ses propres chaînes ARB (voir la note « Langue des textes » du core).
    final label = switch (level.index) {
      0 => l10n.strengthVeryWeak,
      1 => l10n.strengthWeak,
      2 => l10n.strengthOkay,
      3 => l10n.strengthStrong,
      _ => l10n.strengthVeryStrong,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: List.generate(5, (i) {
            final active = i <= level.index && password.isNotEmpty;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  height: 6,
                  decoration: BoxDecoration(
                    color: active
                        ? color
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            );
          }),
        ),
        if (password.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ],
    );
  }
}
