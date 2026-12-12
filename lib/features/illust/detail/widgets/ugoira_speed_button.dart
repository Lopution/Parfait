import 'package:flutter/widgets.dart';

import '../../../../app/theme/func_semantic_tokens.dart';
import '../../../../app/theme/func_tokens.dart';
import '../../../../app/ui/ui.dart';
import '../../../../l10n/context.dart';

/// Playback-speed menu button overlaid on `UgoiraViewer` with localized
/// semantics, tooltip, and a 48x48dp interactive target around the visual pill.
class UgoiraSpeedButton extends StatelessWidget {
  const UgoiraSpeedButton({
    super.key,
    required this.speed,
    required this.onSelected,
  });

  final double speed;
  final ValueChanged<double> onSelected;

  String _format(double value) =>
      value == value.roundToDouble() ? '${value.toInt()}x' : '${value}x';

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.ugoiraPlaybackSpeed;
    final text = _format(speed);
    return ParfaitMenuAnchor<double>(
      edge: ParfaitMenuEdge.end,
      minWidth: 112.0,
      items: [
        for (final option in const [0.5, 1.0, 1.5, 2.0])
          ParfaitMenuItem<double>(
            value: option,
            label: _format(option),
            checked: option == speed,
          ),
      ],
      onSelected: (_, value) => onSelected(value),
      builder: (context, open, _) => ParfaitTooltip(
        message: label,
        child: ParfaitTappable(
          onTap: open,
          semanticLabel: '$label: $text',
          borderRadius: FuncShape.control,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              widthFactor: 1,
              child: DecoratedBox(
                decoration: const ShapeDecoration(
                  color: FuncTokens.imageControl,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: FuncShape.control,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ParfaitSpacing.sm,
                    vertical: ParfaitSpacing.xs,
                  ),
                  child: ExcludeSemantics(
                    child: Text(
                      text,
                      style: ParfaitTheme.typographyOf(
                        context,
                      ).labelMedium.copyWith(color: FuncTokens.white),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
