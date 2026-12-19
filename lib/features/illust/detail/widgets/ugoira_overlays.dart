import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../../app/clipboard.dart';
import '../../../../app/icons/app_icons.dart';
import '../../../../app/icons/ui_icons.dart';
import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/artwork_controls.dart';
import '../../../../app/widgets/display_actions.dart';
import '../../../../app/widgets/errors/error_details.dart';
import '../../../../core/errors/error_category.dart';
import '../../../../core/share/share_service.dart' show shareOriginAt;
import '../../../../core/ugoira/ugoira_decoder.dart';
import '../../../../core/ugoira/ugoira_providers.dart';
import '../../../../core/ugoira/ugoira_repository.dart';
import '../../../../core/ugoira/ugoira_zip.dart';
import '../../../../l10n/context.dart';

/// Failure presented by [UgoiraErrorOverlay]: [message] is the headline,
/// [details] the raw error recorded in the crash log, and [categorized]
/// whether the headline needs the category sentence underneath.
typedef UgoiraFailure = ({String message, Object? details, bool categorized});

/// Builds a localized [UgoiraFailure] for [error].
UgoiraFailure ugoiraFailureFor(BuildContext context, Object error) =>
    switch (error) {
      UgoiraArchiveException() => (
        message: context.l10n.ugoiraArchiveInvalid,
        details: error,
        categorized: false,
      ),
      UgoiraDecodeException() => (
        message: context.l10n.ugoiraFrameCorrupt,
        details: error,
        categorized: false,
      ),
      _ => (
        message: context.l10n.ugoiraLoadFailed,
        details: error,
        categorized: true,
      ),
    };

/// Normalized cumulative end progress for each frame in [asset].
List<double> buildUgoiraCumulativeProgress(UgoiraAsset asset) {
  final frames = asset.metadata.frames;
  if (frames.isEmpty) return const [];
  final totalMs = frames.fold<int>(0, (sum, frame) => sum + frame.delayMs);
  if (totalMs <= 0) {
    return List<double>.generate(
      frames.length,
      (i) => ((i + 1) / frames.length).clamp(0.0, 1.0),
      growable: false,
    );
  }
  var played = 0;
  return List<double>.generate(frames.length, (i) {
    played += frames[i].delayMs;
    return (played / totalMs).clamp(0.0, 1.0);
  }, growable: false);
}

/// Compact dark translucent pill housing the Ugoira filmstrip icon.
class UgoiraBadge extends StatelessWidget {
  const UgoiraBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const RoundedSuperellipseBorder(borderRadius: ParfaitShape.pill),
        color: colors.imageControl,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.xs + ParfaitSpacing.xxs,
          vertical: ParfaitSpacing.xxs,
        ),
        child: Icon(AppIcons.ugoira, color: colors.onImageControl, size: 17),
      ),
    );
  }
}

/// Interactive bottom progress scrubber for [UgoiraViewer]. Supports tap and
/// horizontal drag seeking with a high-contrast white bar over a soft dark
/// scrim pill.
class UgoiraProgressScrubber extends StatefulWidget {
  const UgoiraProgressScrubber({
    super.key,
    required this.progressListenable,
    required this.progressOf,
    required this.onScrubStart,
    required this.onScrubFraction,
    required this.onScrubEnd,
  });

  final Listenable progressListenable;
  final double Function() progressOf;
  final VoidCallback onScrubStart;
  final ValueChanged<double> onScrubFraction;
  final VoidCallback onScrubEnd;

  @override
  State<UgoiraProgressScrubber> createState() => _UgoiraProgressScrubberState();
}

class _UgoiraProgressScrubberState extends State<UgoiraProgressScrubber> {
  static const double _hitHeight = 20;
  static const double _restTrackHeight = 3;
  static const double _dragTrackHeight = 5;

  bool _dragging = false;

  void _seekFromLocal(Offset localPosition, double width) {
    if (width <= 0) return;
    final raw = (localPosition.dx / width).clamp(0.0, 1.0);
    final fraction = Directionality.of(context) == TextDirection.rtl
        ? 1.0 - raw
        : raw;
    widget.onScrubFraction(fraction);
  }

  void _startDrag(Offset localPosition, double width) {
    if (!_dragging) setState(() => _dragging = true);
    widget.onScrubStart();
    _seekFromLocal(localPosition, width);
  }

  void _endDrag() {
    if (_dragging) setState(() => _dragging = false);
    widget.onScrubEnd();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final barHeight = _dragging ? _dragTrackHeight : _restTrackHeight;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              widget.onScrubStart();
              _seekFromLocal(details.localPosition, width);
              widget.onScrubEnd();
            },
            onHorizontalDragStart: (details) =>
                _startDrag(details.localPosition, width),
            onHorizontalDragUpdate: (details) =>
                _seekFromLocal(details.localPosition, width),
            onHorizontalDragEnd: (_) => _endDrag(),
            onHorizontalDragCancel: _endDrag,
            child: SizedBox(
              height: _hitHeight,
              width: double.infinity,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    ParfaitSpacing.xs,
                    0,
                    ParfaitSpacing.xs,
                    ParfaitSpacing.xxs,
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0x73000000),
                      borderRadius: ParfaitShape.pill,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                      child: SizedBox(
                        height: barHeight,
                        width: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0x47FFFFFF),
                            borderRadius: ParfaitShape.pill,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: ListenableBuilder(
                              listenable: widget.progressListenable,
                              builder: (context, child) => FractionallySizedBox(
                                widthFactor: widget.progressOf().clamp(
                                  0.0,
                                  1.0,
                                ),
                                heightFactor: 1,
                                child: child,
                              ),
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Color(0xFFFFFFFF),
                                  borderRadius: ParfaitShape.pill,
                                ),
                              ),
                            ),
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
      ),
    );
  }
}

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

/// Opens the context menu for `UgoiraViewer`.
Future<void> showUgoiraContextMenu(
  BuildContext context, {
  required TapUpDetails details,
  required int illustId,
  required bool hasScheduler,
  required bool playing,
  required bool exporting,
  required VoidCallback onTogglePlayback,
  required VoidCallback onExport,
  required VoidCallback onCancelExport,
  required ValueChanged<Rect?> onShare,
}) {
  final l10n = context.l10n;
  return showDisplayActions(
    context,
    position: details.globalPosition,
    kind: details.kind,
    onLongPress: () {},
    actions: [
      DisplayAction(
        icon: playing ? UiIcons.pause : UiIcons.play,
        label: playing
            ? l10n.pauseDownload
            : !hasScheduler
            ? l10n.start
            : l10n.resumeDownload,
        onSelected: onTogglePlayback,
      ),
      DisplayAction(
        icon: exporting ? UiIcons.close : AppIcons.download,
        label: exporting ? l10n.cancel : l10n.ugoiraSaveGif,
        onSelected: exporting ? onCancelExport : onExport,
      ),
      DisplayAction(
        icon: AppIcons.share,
        label: l10n.share,
        onSelected: () =>
            onShare(shareOriginAt(context, details.globalPosition)),
      ),
      DisplayAction(
        icon: AppIcons.link,
        label: l10n.copyLink,
        onSelected: () => unawaited(
          copyToClipboard(
            context,
            'https://www.pixiv.net/artworks/$illustId',
            message: l10n.linkCopied,
          ),
        ),
      ),
    ],
  );
}
