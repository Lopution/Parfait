import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_button.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';

import '../../l10n/context.dart';
import '../motion/app_overlays.dart';

bool _shortcutsSheetOpen = false;

/// Shows the grouped keyboard shortcut reference dialog. Re-entrant calls
/// while the dialog is already open are ignored so repeated `?` presses never
/// stack duplicate overlays.
Future<void> showKeyboardShortcutsSheet(BuildContext context) async {
  if (_shortcutsSheetOpen) return;
  _shortcutsSheetOpen = true;
  try {
    await showAppAdaptiveDialog<void>(
      context: context,
      maxWidth: 520,
      builder: (_) => const _KeyboardShortcutsDialog(),
    );
  } finally {
    _shortcutsSheetOpen = false;
  }
}

class _KeyboardShortcutsDialog extends StatelessWidget {
  const _KeyboardShortcutsDialog();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    final platform = theme.platform;
    final isApple =
        platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
    final mod = isApple ? 'Cmd' : 'Ctrl';
    final backForward = isApple ? 'Cmd+[ / Cmd+]' : 'Alt+← / Alt+→';

    final groups = [
      (
        title: l10n.shortcutsGroupNavigation,
        items: [
          (label: l10n.shortcutNavBackForward, keys: backForward),
          (label: l10n.shortcutNavTabs, keys: '$mod+1..5'),
          (label: l10n.shortcutNavSearch, keys: '$mod+F / $mod+K / /'),
          (label: l10n.shortcutNavRefresh, keys: '$mod+R / F5'),
          (label: l10n.shortcutNavSettings, keys: '$mod+,'),
          (label: l10n.shortcutNavRailOrBookmarks, keys: '$mod+B'),
          (label: l10n.shortcutNavSelectAll, keys: '$mod+A'),
          (label: l10n.shortcutCloseTab, keys: '$mod+W'),
          (label: l10n.shortcutNextTab, keys: 'Ctrl+Tab'),
          (label: l10n.shortcutNavShortcuts, keys: '? / $mod+/'),
        ],
      ),
      (
        title: l10n.shortcutsGroupArtwork,
        items: [
          (label: l10n.shortcutArtworkBookmark, keys: 'B / Shift+B'),
          (label: l10n.shortcutArtworkSave, keys: 'S / $mod+S'),
          (label: l10n.shortcutArtworkCopy, keys: '$mod+C'),
          (label: l10n.shortcutArtworkChrome, keys: 'F'),
          (label: l10n.shortcutArtworkInfo, keys: 'I'),
          (label: l10n.shortcutArtworkSwitchWork, keys: '[ / ] / Shift+←/→'),
          (label: l10n.shortcutArtworkSwitchPage, keys: '← / → / J / K'),
          (label: l10n.shortcutArtworkZoom, keys: '+ / - / 0'),
        ],
      ),
      (
        title: l10n.shortcutsGroupNovel,
        items: [
          (label: l10n.shortcutArtworkBookmark, keys: 'B'),
          (label: l10n.shortcutNovelToc, keys: 'T'),
          (label: l10n.shortcutArtworkChrome, keys: 'F'),
          (
            label: l10n.shortcutNovelNavigate,
            keys: '← / → / ↑ / ↓ / Space / Home / End',
          ),
        ],
      ),
    ];

    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ParfaitSpacing.xl,
            ParfaitSpacing.lg,
            ParfaitSpacing.xl,
            ParfaitSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.keyboardShortcutsTitle,
                      style: theme.typography.titleLarge,
                    ),
                  ),
                  ParfaitButton.quiet(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      (context.maybeL10n?.closeButtonTooltip ??
                          'closeButtonTooltip'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ParfaitSpacing.md),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < groups.length; i++) ...[
                        if (i > 0) const SizedBox(height: ParfaitSpacing.lg),
                        Text(
                          groups[i].title,
                          style: theme.typography.labelLarge.copyWith(
                            color: theme.colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: ParfaitSpacing.xs),
                        for (final item in groups[i].items)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: ParfaitSpacing.xs,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    item.label,
                                    style: theme.typography.bodyMedium,
                                  ),
                                ),
                                const SizedBox(width: ParfaitSpacing.md),
                                _ShortcutKeyBadge(label: item.keys),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShortcutKeyBadge extends StatelessWidget {
  const _ShortcutKeyBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.surfaces.floating,
        borderRadius: ParfaitShape.badge,
        border: Border.all(color: theme.colors.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.sm,
          vertical: ParfaitSpacing.xs,
        ),
        child: Text(
          label,
          style: theme.typography.bodySmall.copyWith(
            color: theme.colors.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
