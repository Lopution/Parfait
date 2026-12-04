import 'package:flutter/widgets.dart';

import '../../app/icons/ui_icons.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';

/// Outlined progress pill shown in the novel reader bottom chrome bar.
class NovelReaderProgressPill extends StatelessWidget {
  const NovelReaderProgressPill({
    super.key,
    required this.label,
    required this.semanticsLabel,
    required this.foreground,
    required this.outlineAlpha,
    required this.onTap,
  });

  final String label;
  final String semanticsLabel;
  final Color foreground;
  final double outlineAlpha;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = ParfaitTheme.of(
      context,
    ).typography.bodyMedium.copyWith(color: foreground).tabular;
    return ParfaitSurface(
      color: const Color(0x00000000),
      borderRadius: ParfaitShape.pill,
      borderSide: BorderSide(color: foreground.withValues(alpha: outlineAlpha)),
      child: ParfaitTappable(
        borderRadius: ParfaitShape.pill,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: FuncSpacing.md,
            vertical: FuncSpacing.xs,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                semanticsLabel: semanticsLabel,
                maxLines: 1,
                style: style,
              ),
              const SizedBox(width: FuncSpacing.xs),
              Icon(UiIcons.expandLess, size: 18, color: foreground),
            ],
          ),
        ),
      ),
    );
  }
}
