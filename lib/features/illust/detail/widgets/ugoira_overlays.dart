import 'package:flutter/widgets.dart';

import '../../../../app/icons/app_icons.dart';
import '../../../../app/icons/ui_icons.dart';
import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/artwork_controls.dart';
import '../../../../app/widgets/errors/error_details.dart';
import '../../../../core/errors/error_category.dart';
import '../../../../core/ugoira/ugoira_providers.dart';
import '../../../../l10n/context.dart';

/// Failure presented by [UgoiraErrorOverlay]: [message] is the headline,
/// [details] the raw error recorded in the crash log, and [categorized]
/// whether the headline needs the category sentence underneath.
typedef UgoiraFailure = ({String message, Object? details, bool categorized});

class UgoiraPlayOverlay extends StatelessWidget {
  const UgoiraPlayOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Icon(AppIcons.playCircle, size: 70, color: Color(0xFFFFFFFF)),
    );
  }
}

class UgoiraErrorOverlay extends StatelessWidget {
  const UgoiraErrorOverlay({
    super.key,
    required this.failure,
    required this.onRetry,
  });

  final UgoiraFailure failure;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final error = failure.details;
    return ColoredBox(
      color: const Color(0x99000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(ParfaitSpacing.lg),
          // The scrim is dark regardless of the app theme, so the overlay
          // pins a dark scheme — otherwise the retry button would take
          // light-surface colors and disappear.
          child: ParfaitThemeScope.dark(
            context: context,
            child: Builder(
              builder: (context) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    failure.message,
                    style: TextStyle(
                      color: ParfaitTheme.colorsOf(context).onImageControl,
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: ParfaitSpacing.sm),
                    if (failure.categorized)
                      Text(
                        errorCategoryText(context, categorizeError(error)),
                        style: ParfaitTheme.of(context).typography.bodySmall
                            .copyWith(
                              color: ParfaitTheme.colorsOf(
                                context,
                              ).onImageControl.withAlpha(204),
                            ),
                      ),
                    FailureReport(action: failure.message, error: error),
                  ],
                  const SizedBox(height: ParfaitSpacing.sm),
                  ParfaitButton.quiet(
                    onPressed: onRetry,
                    child: Text(context.l10n.retry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Always-visible GIF export entry (R5). Unlocks on-demand archive fetch
/// without requiring playback first; while exporting, expands into a compact
/// progress + cancel capsule that stays synchronized across detail re-entries.
class UgoiraExportButton extends StatelessWidget {
  const UgoiraExportButton({
    super.key,
    required this.exportState,
    required this.onExport,
    required this.onCancel,
  });

  final UgoiraExportTaskState? exportState;
  final VoidCallback onExport;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final phase = exportState?.phase;
    // Over the artwork: pin a dark scheme so active spinner, failed/succeeded
    // semantic glyphs, tooltips, and hover/focus states stay readable on the
    // dark floating pill regardless of app brightness.
    return ParfaitThemeScope.dark(
      context: context,
      child: Builder(
        builder: (context) {
          final colors = ParfaitTheme.colorsOf(context);
          if (exportState?.isActive == true) {
            final progress = exportState!.progress;
            final tooltip = phase == UgoiraExportPhase.preparing
                ? l10n.ugoiraPreparingExport
                : l10n.ugoiraExporting(((progress ?? 0) * 100).round());
            return ArtworkControls.pill(
              context: context,
              darkSurface: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParfaitTooltip(
                    message: tooltip,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: ParfaitSpacing.md,
                        end: ParfaitSpacing.xs,
                      ),
                      child: ParfaitSpinner(
                        size: 20,
                        value: progress == null || progress == 0
                            ? null
                            : progress,
                        strokeWidth: 2,
                        color: colors.onImageControl,
                        trackColor: colors.onImageControl.withValues(
                          alpha: 0.28,
                        ),
                      ),
                    ),
                  ),
                  ParfaitButton.iconCircle(
                    tooltip: l10n.cancel,
                    onPressed: onCancel,
                    icon: UiIcons.close,
                    iconSize: 18,
                    foregroundColor: colors.onImageControl,
                  ),
                ],
              ),
            );
          }

          final failed = phase == UgoiraExportPhase.failed;
          final succeeded = phase == UgoiraExportPhase.succeeded;
          return ParfaitButton.iconCircle(
            floating: true,
            tooltip: failed ? l10n.retry : l10n.ugoiraSaveGif,
            onPressed: onExport,
            icon: failed
                ? UiIcons.errorOutline
                : (succeeded ? AppIcons.downloadDone : AppIcons.download),
            foregroundColor: failed
                ? colors.danger
                : (succeeded ? colors.accentGraphic : colors.onImageControl),
          );
        },
      ),
    );
  }
}
