import 'package:flutter/widgets.dart';

import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/fit_label.dart';
import '../../../../l10n/context.dart';

/// Playback-speed menu button overlaid on `UgoiraViewer` with localized
/// semantics, tooltip, and a 48x48dp interactive target around the visual pill.
class UgoiraSpeedButton extends StatelessWidget {
  const UgoiraSpeedButton({
    super.key,
    required this.speed,
    required this.onSelected,
  });

  static const _options = [0.5, 1.0, 1.5, 2.0];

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
        for (final option in _options)
          ParfaitMenuItem<double>(
            value: option,
            label: _format(option),
            checked: option == speed,
          ),
      ],
      onSelected: (_, value) => onSelected(value),
      builder: (context, open, _) {
        final theme = ParfaitTheme.of(context);
        final textStyle = ParfaitTypography.tabular(
          theme.typography.labelMedium.copyWith(
            color: theme.colors.onImageControl,
          ),
        );
        final labelWidth = LabelFit.maxWidth(context, [
          for (final option in _options) _format(option),
        ], textStyle);
        return ParfaitTooltip(
          message: label,
          child: ParfaitTappable(
            onTap: open,
            semanticLabel: '$label: $text',
            borderRadius: ParfaitShape.control,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Center(
                widthFactor: 1,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: theme.colors.imageControl,
                    shape: const RoundedSuperellipseBorder(
                      borderRadius: ParfaitShape.control,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParfaitSpacing.sm,
                      vertical: ParfaitSpacing.xs,
                    ),
                    child: ExcludeSemantics(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: labelWidth),
                        child: Text(
                          text,
                          textAlign: TextAlign.center,
                          style: textStyle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
