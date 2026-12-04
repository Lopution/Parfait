import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_progress.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';

/// Shared linear progress bar backed by pure-widgets [ParfaitProgressBar].
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    this.value,
    this.minHeight,
    this.semanticsLabel,
  });

  final double? value;
  final double? minHeight;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final track = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.insetDeep,
    );
    return ParfaitProgressBar(
      value: value,
      height: minHeight ?? 4,
      semanticsLabel: semanticsLabel,
      trackColor: track,
      fillColor: colors.accentFill,
    );
  }
}
