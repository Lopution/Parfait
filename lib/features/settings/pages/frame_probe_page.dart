import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/widgets/app_top_bar.dart';
import '../../../core/debug/frame_probe.dart';
import '../../../core/debug/hero_anomaly_log.dart';
import '../../../core/image/image_worker_providers.dart';
import '../../../core/platform/platform_caps.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/clipboard.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';

/// Dev-only frame probe page: record timings while scrolling a feed, then
/// copy the build/raster percentile report for offline analysis. Only
/// reachable in debug/profile builds — the settings tile is release-gated.
/// The image worker's state rides along: queue depth and disk usage explain
/// what the frames were waiting on. Below, the Hero flights the self-check
/// logged ([HeroAnomalyLog]).
class FrameProbePage extends ConsumerStatefulWidget {
  const FrameProbePage({super.key});

  @override
  ConsumerState<FrameProbePage> createState() => _FrameProbePageState();
}

class _FrameProbePageState extends ConsumerState<FrameProbePage> {
  Timer? _ticker;
  String? _report;
  String? _worker;
  List<String>? _anomalies;

  bool get _recording => FrameProbe.instance.recording;

  @override
  void initState() {
    super.initState();
    // Re-entering while a recording is still live: resume the ticker so the
    // status bar keeps refreshing — the probe itself never stopped.
    if (_recording) _startTicker();
    unawaited(_refreshWorker());
    unawaited(_readAnomalies());
  }

  Future<void> _readAnomalies() async {
    final anomalies = await ref.read(heroAnomalyLogProvider).read();
    if (mounted) setState(() => _anomalies = anomalies);
  }

  Future<void> _clearAnomalies() async {
    await ref.read(heroAnomalyLogProvider).clear();
    await _readAnomalies();
  }

  Future<String> _describeWorker() async =>
      (await ref.read(imageWorkerProvider).snapshot()).describe();

  Future<void> _refreshWorker() async {
    final worker = await _describeWorker();
    if (mounted) setState(() => _worker = worker);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    // Deliberately no FrameProbe.stop(): the recording's whole point is to
    // sample a different page, so leaving this page must not end it.
    super.dispose();
  }

  void _startTicker() {
    _ticker ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      setState(() {});
      unawaited(_refreshWorker());
    });
  }

  void _start() {
    setState(() {
      _report = null;
      FrameProbe.instance.start();
      _startTicker();
    });
  }

  Future<void> _stop() async {
    _ticker?.cancel();
    _ticker = null;
    FrameProbe.instance.stop();
    final report = FrameProbe.instance.report();
    final display = await _describeDisplay();
    final worker = await _describeWorker();
    if (!mounted) return;
    setState(() {
      _worker = worker;
      _report = '$report$display$worker';
    });
  }

  /// The panel modes Android lists: MainActivity's surface vote asks for
  /// the highest rate here, so a list topping out above the reported
  /// refresh rate means the vote can pull the panel into a faster mode.
  Future<String> _describeDisplay() async {
    if (kIsWeb || !ref.read(platformCapsProvider).isAndroid) return '';
    try {
      final supported = await FlutterDisplayMode.supported;
      final active = await FlutterDisplayMode.active;
      final modes = {
        for (final mode in supported)
          // Skips the plugin's synthetic `auto` entry (all zeros).
          if (mode.refreshRate > 0)
            '${mode.width}x${mode.height}@${mode.refreshRate.toStringAsFixed(1)}',
      };
      return 'display modes: ${modes.join(', ')}\n'
          'active mode: ${active.width}x${active.height}'
          '@${active.refreshRate.toStringAsFixed(1)}\n';
    } on PlatformException catch (error) {
      return 'display modes: unavailable (${error.code})\n';
    } on MissingPluginException {
      return 'display modes: unavailable (missing plugin)\n';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(context.l10n.frameProbeTitle),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.all(FuncSpacing.lg),
          children: [
            Text(
              context.l10n.frameProbeHint,
              style: theme.typography.bodySmall,
            ),
            const SizedBox(height: FuncSpacing.md),
            if (_recording)
              ParfaitSurface(
                level: SurfaceLevel.group,
                borderRadius: ParfaitShape.card,
                padding: const EdgeInsets.symmetric(
                  horizontal: FuncSpacing.md,
                  vertical: FuncSpacing.sm,
                ),
                child: Row(
                  children: [
                    Icon(
                      UiIcons.recordDot,
                      size: 16,
                      color: theme.colors.danger,
                    ),
                    const SizedBox(width: FuncSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${context.l10n.frameProbeRecording} · '
                            '${FrameProbe.instance.frameCount} frames',
                            style: ParfaitTypography.tabular(
                              theme.typography.bodyMedium,
                            ),
                          ),
                          if (FrameProbe.instance.isFull)
                            Text(
                              context.l10n.frameProbeCapHint,
                              style: theme.typography.bodySmall.copyWith(
                                color: theme.colors.danger,
                              ),
                            ),
                        ],
                      ),
                    ),
                    ParfaitButton.quiet(
                      onPressed: _stop,
                      child: Text(context.l10n.frameProbeStop),
                    ),
                  ],
                ),
              )
            else
              ParfaitButton.primary(
                onPressed: _start,
                icon: UiIcons.recordDot,
                child: Text(context.l10n.frameProbeStart),
              ),
            if (_worker case final worker?) ...[
              const SizedBox(height: FuncSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      worker.trimRight(),
                      style: theme.typography.bodySmall.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  ParfaitButton.iconCircle(
                    onPressed: _refreshWorker,
                    tooltip: context.l10n.refresh,
                    icon: UiIcons.refresh,
                  ),
                ],
              ),
            ],
            const SizedBox(height: FuncSpacing.lg),
            if (_report case final report?) ...[
              ParfaitSelectableText(
                report,
                style: theme.typography.bodySmall.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: ParfaitButton.quiet(
                  compact: true,
                  onPressed: () => copyToClipboard(
                    context,
                    report,
                    message: context.l10n.networkProbeCopied,
                  ),
                  icon: AppIcons.copy,
                  child: Text(context.l10n.copy),
                ),
              ),
            ],
            const SizedBox(height: FuncSpacing.xl),
            ..._buildAnomalies(context),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildAnomalies(BuildContext context) {
    final typography = ParfaitTheme.of(context).typography;
    final anomalies = _anomalies;
    final text = anomalies?.join('\n\n');
    return [
      Text(context.l10n.heroAnomalyTitle, style: typography.titleSmall),
      const SizedBox(height: FuncSpacing.xs),
      Text(context.l10n.heroAnomalyHint, style: typography.bodySmall),
      const SizedBox(height: FuncSpacing.md),
      if (anomalies != null && anomalies.isEmpty)
        Text(context.l10n.heroAnomalyEmpty, style: typography.bodyMedium)
      else if (text != null) ...[
        ParfaitSelectableText(
          text,
          style: typography.bodySmall.copyWith(fontFamily: 'monospace'),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ParfaitButton.quiet(
              onPressed: _clearAnomalies,
              child: Text(context.l10n.heroAnomalyClear),
            ),
            ParfaitButton.quiet(
              compact: true,
              onPressed: () => copyToClipboard(
                context,
                text,
                message: context.l10n.networkProbeCopied,
              ),
              icon: AppIcons.copy,
              child: Text(context.l10n.copy),
            ),
          ],
        ),
      ],
    ];
  }
}
