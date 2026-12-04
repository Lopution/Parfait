import 'package:flutter/widgets.dart';

import '../icons/app_icons.dart';
import '../layout/content_widths.dart';
import '../navigation/keyboard_back.dart';
import '../ui/primitives/parfait_surface.dart';
import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'search_keyword_pills.dart';

/// Looks like a search field, acts as a button: the input page owns typing
/// (`0` `material_ui`).
class SearchFieldButton extends StatelessWidget {
  const SearchFieldButton({
    super.key,
    required this.text,
    required this.onTap,
    this.isHint = false,
    this.tapHint,
  });

  static const double height = 48;
  static const double maxWidth = ContentWidths.management;

  final String text;
  final VoidCallback onTap;
  final bool isHint;
  final String? tapHint;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final fill = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.inset,
    );
    final field = ParfaitSurface(
      color: fill,
      borderRadius: ParfaitShape.pill,
      clipContent: true,
      child: ParfaitTappable(
        onTap: onTap,
        onTapHint: tapHint,
        borderRadius: ParfaitShape.pill,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.pressOverlay,
        focusRingColor: colors.focusRing,
        minSize: const Size(0, height),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
          child: Row(
            children: [
              Icon(AppIcons.search, color: colors.textSecondary, size: 20),
              const SizedBox(width: ParfaitSpacing.md),
              Expanded(child: isHint ? _hint(theme) : _query(theme)),
            ],
          ),
        ),
      ),
    );
    return SearchShortcutAnchor(
      onTrigger: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: field,
      ),
    );
  }

  Widget _hint(ParfaitThemeData theme) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: theme.typography.bodyLarge.copyWith(
      color: theme.colors.textSecondary,
    ),
  );

  Widget _query(ParfaitThemeData theme) => SearchKeywordPills(
    text: text,
    child: Text.rich(
      searchKeywordSpan(
        text,
        theme.typography.bodyLarge.copyWith(color: theme.colors.textPrimary),
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );
}
