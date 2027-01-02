import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/icons/app_icons.dart';
import '../../../../app/icons/ui_icons.dart';
import '../../../../app/motion/page_transitions.dart'
    show PixelSnappedOffsetAnimation;
import '../../../../app/motion/state_icon_switcher.dart';
import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/bookmark_switch_button.dart';
import '../../../../app/widgets/prompt_anchor.dart';
import '../../../../core/download/download_task.dart' show DownloadEvent;
import '../../../../core/download/download_providers.dart';
import '../../../../core/entity/illust_entity.dart';
import '../../../../core/illust/illust_download_controller.dart';
import '../../../../core/settings/theme_appearance_settings.dart';
import '../../../../core/ugoira/ugoira_providers.dart';
import '../../../../l10n/context.dart';

/// The detail page's compact floating actions in thumb reach, centered at the
/// bottom edge: download and bookmark on a floating capsule (`DETAIL-09`),
/// rendered via liquid glass when enabled or an opaque lifted surface under
/// `GlassMaterialMode.none`.
class DetailActionBar extends StatefulWidget {
  const DetailActionBar({
    super.key,
    required this.entity,
    required this.visibility,
    required this.onDownload,
  });

  /// Height of the compact capsule itself: a 48dp button and its padding.
  static const double height = 56;

  /// Gap between the capsule and the bottom safe edge.
  static const double margin = ParfaitSpacing.sm;

  /// What the bar covers at the screen bottom while shown; the page pads
  /// its scroll end by this so the last content can clear it.
  static double restingExtent(BuildContext context) =>
      height + margin + MediaQuery.paddingOf(context).bottom;

  final IllustEntity entity;
  final Animation<double> visibility;
  final VoidCallback onDownload;

  @override
  State<DetailActionBar> createState() => _DetailActionBarState();
}

class _DetailActionBarState extends State<DetailActionBar> {
  /// The height the bar covers right now, for the prompt anchor.
  final _visibleExtent = ValueNotifier<double>(0);
  late final _hidden = ValueNotifier<bool>(widget.visibility.value == 0);
  late Animation<Offset> _slide = widget.visibility.drive(_slideTween);
  static final _slideTween = Tween<Offset>(
    begin: const Offset(0, 1.0),
    end: Offset.zero,
  );
  double _restingExtent = 0;
  double _holdShown = 1.0;

  @override
  void initState() {
    super.initState();
    widget.visibility
      ..addListener(_publish)
      ..addStatusListener(_onVisibilityStatus);
  }

  @override
  void didUpdateWidget(covariant DetailActionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.visibility, widget.visibility)) {
      oldWidget.visibility
        ..removeListener(_publish)
        ..removeStatusListener(_onVisibilityStatus);
      widget.visibility
        ..addListener(_publish)
        ..addStatusListener(_onVisibilityStatus);
      _slide = widget.visibility.drive(_slideTween);
      _publish();
    }
  }

  @override
  void dispose() {
    widget.visibility
      ..removeListener(_publish)
      ..removeStatusListener(_onVisibilityStatus);
    _visibleExtent.dispose();
    _hidden.dispose();
    super.dispose();
  }

  void _onVisibilityStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _holdShown != 1.0 && mounted) {
      setState(() {});
    }
  }

  void _publish() {
    final shown = widget.visibility.value;
    _visibleExtent.value =
        math.max(0.0, _restingExtent - ParfaitSpacing.sm) * shown;
    final isHidden = shown == 0;
    if (_hidden.value != isHidden) {
      _hidden.value = isHidden;
      if (!isHidden && _holdShown != shown && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _holdShown != widget.visibility.value.clamp(0.0, 1.0)) {
            setState(() {});
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    _restingExtent = DetailActionBar.restingExtent(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // Written during build: the anchor only relayouts on it.
    _publish();
    return _host(context, bottomInset, _toolbar(context, bottomInset));
  }

  Widget _toolbar(BuildContext context, double bottomInset) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final isGlass =
        LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none;
    final travel =
        DetailActionBar.height + DetailActionBar.margin + bottomInset;
    final shown = widget.visibility.value.clamp(0.0, 1.0);
    _holdShown = shown;
    final hold = isGlass
        ? Rect.fromLTRB(
            0,
            -(1.0 - shown) * travel - ParfaitSpacing.xs,
            1,
            DetailActionBar.height + shown * travel + ParfaitSpacing.xs,
          )
        : null;
    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.sm,
        vertical: ParfaitSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DetailDownloadButton(
            entity: widget.entity,
            onPressed: widget.onDownload,
          ),
          SizedBox(
            height: ParfaitSpacing.xl,
            child: ParfaitDivider.vertical(
              width: ParfaitSpacing.sm,
              thickness: 1,
              color: colors.neutralHairline,
            ),
          ),
          BookmarkSwitchButton(
            illustId: widget.entity.id,
            title: widget.entity.title,
          ),
        ],
      ),
    );
    return ParfaitGlassInteractive(
      enabled: isGlass,
      child: content,
      builder: (_, pressed, child) => LiquidGlassSurface(
        borderRadius: ParfaitShape.pill,
        style: LiquidGlassStyle.pill(colors),
        opaqueColor: colors.surfaces.floating,
        shadows: isGlass
            ? ParfaitElevation.none
            : (theme.isDark
                  ? ParfaitElevation.floatingDark
                  : ParfaitElevation.floatingLight),
        pressed: pressed,
        hold: hold,
        steadyFrost: hold != null,
        child: child!,
      ),
    );
  }

  Widget _host(BuildContext context, double bottomInset, Widget toolbar) {
    final content = SafeArea(
      top: false,
      minimum: EdgeInsets.only(bottom: bottomInset + DetailActionBar.margin),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
          child: toolbar,
        ),
      ),
    );
    final heightPx = _restingExtent * MediaQuery.devicePixelRatioOf(context);
    return PromptAnchor(
      extent: _visibleExtent,
      child: ValueListenableBuilder<bool>(
        valueListenable: _hidden,
        child: RepaintBoundary(
          child: SlideTransition(
            position: PixelSnappedOffsetAnimation(_slide, heightPx: heightPx),
            child: content,
          ),
        ),
        builder: (_, hidden, child) => Visibility(
          visible: !hidden,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: ExcludeSemantics(
            excluding: hidden,
            child: IgnorePointer(ignoring: hidden, child: child),
          ),
        ),
      ),
    );
  }
}

/// Download every page; the icon follows the whole work: a ring while
/// pages are in flight, a check once all are saved, an alert after a
/// failure. It follows the manager's change stream itself, so progress
/// ticks redraw this button rather than the page.
class DetailDownloadButton extends ConsumerStatefulWidget {
  const DetailDownloadButton({
    super.key,
    required this.entity,
    required this.onPressed,
  });

  final IllustEntity entity;
  final VoidCallback onPressed;

  @override
  ConsumerState<DetailDownloadButton> createState() =>
      _DetailDownloadButtonState();
}

class _DetailDownloadButtonState extends ConsumerState<DetailDownloadButton> {
  StreamSubscription<DownloadEvent>? _changes;

  @override
  void initState() {
    super.initState();
    _changes = ref.read(downloadManagerProvider).events.listen((event) {
      if (mounted && event.snapshot.illustId == widget.entity.id) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final l10n = context.l10n;
    if (widget.entity.isUgoira) {
      final exportState = ref.watch(
        ugoiraExportControllerProvider.select((m) => m[widget.entity.id]),
      );
      final (state, progress, tooltip) = switch (exportState?.phase) {
        UgoiraExportPhase.preparing => (
          IllustPageSaveState.downloading,
          null,
          l10n.ugoiraPreparingExport,
        ),
        UgoiraExportPhase.running || UgoiraExportPhase.finalizing => (
          IllustPageSaveState.downloading,
          exportState!.progress,
          l10n.ugoiraExporting(((exportState.progress ?? 0) * 100).round()),
        ),
        UgoiraExportPhase.succeeded => (
          IllustPageSaveState.exist,
          null,
          l10n.ugoiraSaved,
        ),
        UgoiraExportPhase.failed => (
          IllustPageSaveState.error,
          null,
          l10n.ugoiraSaveFailed,
        ),
        _ => (IllustPageSaveState.none, null, l10n.ugoiraSaveGif),
      };
      return _buildButton(
        colors: colors,
        state: state,
        progress: progress,
        tooltip: tooltip,
        onPressed: state == IllustPageSaveState.downloading
            ? null
            : widget.onPressed,
      );
    }
    final save = ref
        .watch(illustDownloadControllerProvider)
        .workStateFor(widget.entity);
    return _buildButton(
      colors: colors,
      state: save.state,
      progress: save.progress,
      tooltip: switch (save.state) {
        IllustPageSaveState.none => l10n.downloadAll,
        IllustPageSaveState.downloading => l10n.downloadRunning,
        IllustPageSaveState.exist => l10n.detailDownloaded,
        IllustPageSaveState.error => l10n.downloadFailed,
      },
      onPressed: widget.onPressed,
    );
  }

  Widget _buildButton({
    required ParfaitColorTokens colors,
    required IllustPageSaveState state,
    required double? progress,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return ParfaitButton.iconCircle(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: 24,
      iconWidget: StateIconSwitcher(
        value: state,
        child: switch (state) {
          IllustPageSaveState.downloading => ParfaitSpinner(
            size: 22,
            // Nothing measured yet (queued, unknown length): spin.
            value: progress == null || progress == 0 ? null : progress,
            strokeWidth: 2.5,
            excludeFromSemantics: true,
          ),
          IllustPageSaveState.exist => Icon(
            AppIcons.downloadDone,
            color: colors.accentGraphic,
          ),
          IllustPageSaveState.error => Icon(
            UiIcons.errorOutline,
            color: colors.danger,
          ),
          IllustPageSaveState.none => const Icon(AppIcons.download),
        },
      ),
    );
  }
}
