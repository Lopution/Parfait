import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts of compositing layers in the current `RenderView` layer tree.
///
/// Mirrors the layer categories tracked by `tool/perf/parfait_perf_main.dart`
/// so headless widget tests catch resting offscreen passes before devices do.
@immutable
class LayerCensus {
  const LayerCensus({
    required this.opacity,
    required this.opacityTranslucent,
    required this.backdropFilter,
    required this.shaderMask,
    required this.clipPath,
    required this.imageFilter,
    required this.colorFilter,
    required this.total,
  });

  const LayerCensus.zero()
    : opacity = 0,
      opacityTranslucent = 0,
      backdropFilter = 0,
      shaderMask = 0,
      clipPath = 0,
      imageFilter = 0,
      colorFilter = 0,
      total = 0;

  /// All [OpacityLayer] nodes (matching `parfait_perf_main.dart` and
  /// `home_branch_stack_test.dart`).
  final int opacity;

  /// Subset of [opacity] whose alpha is strictly between 0 and 255.
  final int opacityTranslucent;
  final int backdropFilter;
  final int shaderMask;
  final int clipPath;
  final int imageFilter;
  final int colorFilter;
  final int total;

  @override
  String toString() =>
      'LayerCensus(opacity: $opacity [translucent: $opacityTranslucent], '
      'backdropFilter: $backdropFilter, shaderMask: $shaderMask, '
      'clipPath: $clipPath, imageFilter: $imageFilter, '
      'colorFilter: $colorFilter, total: $total)';
}

/// Walks the active `RenderView` debug layer tree and tallies layer types.
LayerCensus collectLayerCensus(WidgetTester tester) {
  final root = tester.binding.renderViews.first.debugLayer;
  if (root == null) return const LayerCensus.zero();

  var opacity = 0;
  var opacityTranslucent = 0;
  var backdropFilter = 0;
  var shaderMask = 0;
  var clipPath = 0;
  var imageFilter = 0;
  var colorFilter = 0;
  var total = 0;

  void walk(Layer layer) {
    total++;
    if (layer is OpacityLayer) {
      opacity++;
      if (layer.alpha case final alpha? when alpha > 0 && alpha < 255) {
        opacityTranslucent++;
      }
    } else if (layer is BackdropFilterLayer) {
      backdropFilter++;
    } else if (layer is ShaderMaskLayer) {
      shaderMask++;
    } else if (layer is ClipPathLayer) {
      clipPath++;
    } else if (layer is ImageFilterLayer) {
      imageFilter++;
    } else if (layer is ColorFilterLayer) {
      colorFilter++;
    }
    if (layer is ContainerLayer) {
      for (
        var child = layer.firstChild;
        child != null;
        child = child.nextSibling
      ) {
        walk(child);
      }
    }
  }

  walk(root);
  return LayerCensus(
    opacity: opacity,
    opacityTranslucent: opacityTranslucent,
    backdropFilter: backdropFilter,
    shaderMask: shaderMask,
    clipPath: clipPath,
    imageFilter: imageFilter,
    colorFilter: colorFilter,
    total: total,
  );
}

/// Asserts that a resting screen holds no unexpected offscreen layers.
void expectRestingLayerHygiene(
  WidgetTester tester, {
  int maxOpacity = 0,
  int maxBackdropFilter = 0,
  int maxShaderMask = 0,
  String? reason,
}) {
  final census = collectLayerCensus(tester);
  final prefix = reason == null ? '' : '$reason — ';
  expect(
    census.opacity,
    lessThanOrEqualTo(maxOpacity),
    reason: '${prefix}unexpected resting OpacityLayer: $census',
  );
  expect(
    census.backdropFilter,
    lessThanOrEqualTo(maxBackdropFilter),
    reason: '${prefix}unexpected resting BackdropFilterLayer: $census',
  );
  expect(
    census.shaderMask,
    lessThanOrEqualTo(maxShaderMask),
    reason: '${prefix}unexpected resting ShaderMaskLayer: $census',
  );
}

/// Render probe counting `performLayout` passes on its subtree to detect
/// route/sheet reparenting and redundant layout invalidations.
class LayoutCountProbe extends SingleChildRenderObjectWidget {
  const LayoutCountProbe({
    super.key,
    required this.onLayout,
    super.child = const SizedBox.expand(),
  });

  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLayoutCountProbe(onLayout);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderLayoutCountProbe).onLayout = onLayout;
  }
}

class _RenderLayoutCountProbe extends RenderProxyBox {
  _RenderLayoutCountProbe(this.onLayout);

  VoidCallback onLayout;

  @override
  void performLayout() {
    onLayout();
    super.performLayout();
  }
}

/// One offending [TransformLayer] or [OffsetLayer] translation wrapping a
/// visible [RenderParagraph] at a fractional physical-pixel offset.
@immutable
class UnsnappedTranslation {
  const UnsnappedTranslation({
    required this.text,
    required this.layerType,
    required this.logicalOffset,
    required this.dxError,
    required this.dyError,
  });

  final String text;
  final String layerType;
  final Offset logicalOffset;
  final double dxError;
  final double dyError;

  @override
  String toString() =>
      '$layerType offset=$logicalOffset (pxErr dx=${dxError.toStringAsFixed(3)}, '
      'dy=${dyError.toStringAsFixed(3)}) wrapping "$text"';
}

double _fractionalPixelError(double logicalOffset, double dpr) {
  final px = logicalOffset * dpr;
  return (px - px.roundToDouble()).abs();
}

/// Captures global top-left coordinates of visible [RenderParagraph] nodes
/// (optionally scoped under [scope]) for delta-based snap checks via
/// [findUnsnappedTranslationDeltas].
Map<RenderParagraph, Offset> captureParagraphPositions(
  WidgetTester tester, {
  Finder? scope,
}) {
  final target = scope == null
      ? find.byType(RichText)
      : find.descendant(of: scope, matching: find.byType(RichText));
  final positions = <RenderParagraph, Offset>{};
  for (final element in target.evaluate()) {
    final ro = element.renderObject;
    if (ro is! RenderParagraph ||
        !ro.attached ||
        !ro.hasSize ||
        ro.size.isEmpty) {
      continue;
    }
    positions[ro] = ro.localToGlobal(Offset.zero);
  }
  return positions;
}

/// Inspects visible [RenderParagraph] nodes (optionally scoped under [scope])
/// and returns every translation delta from [baseline] (captured via
/// [captureParagraphPositions]) that does not land on an integer physical pixel
/// at [dpr] within [tol]. Measures `currentPos - baselinePos` directly via
/// [RenderBox.localToGlobal], catching `TransformLayer`, `OffsetLayer`, and
/// render-object transform shifts while staying immune to static layout offsets.
List<UnsnappedTranslation> findUnsnappedTranslationDeltas(
  WidgetTester tester, {
  required double dpr,
  required Map<RenderParagraph, Offset> baseline,
  double tol = 0.01,
  Finder? scope,
}) {
  final target = scope == null
      ? find.byType(RichText)
      : find.descendant(of: scope, matching: find.byType(RichText));
  final findings = <UnsnappedTranslation>[];

  for (final element in target.evaluate()) {
    final ro = element.renderObject;
    if (ro is! RenderParagraph ||
        !ro.attached ||
        !ro.hasSize ||
        ro.size.isEmpty) {
      continue;
    }
    final start = baseline[ro];
    if (start == null) continue;
    final delta = ro.localToGlobal(Offset.zero) - start;
    final dxErr = _fractionalPixelError(delta.dx, dpr);
    final dyErr = _fractionalPixelError(delta.dy, dpr);
    if (dxErr > tol || dyErr > tol) {
      findings.add(
        UnsnappedTranslation(
          text: ro.text.toPlainText(includeSemanticsLabels: false),
          layerType: 'Delta',
          logicalOffset: delta,
          dxError: dxErr,
          dyError: dyErr,
        ),
      );
    }
  }
  return findings;
}

double _maxEdgeDelta(Rect a, Rect b) {
  final deltas = [
    (a.left - b.left).abs(),
    (a.top - b.top).abs(),
    (a.right - b.right).abs(),
    (a.bottom - b.bottom).abs(),
    (a.width - b.width).abs(),
    (a.height - b.height).abs(),
  ];
  return deltas.reduce(math.max);
}

/// Snapshots [anchors] rects before [action], samples immediately, at each
/// delay in [sampleSteps], and across bounded settle frames (never
/// `pumpAndSettle`, so looping spinners terminate cleanly), then enforces
/// shrinking-ratchet stability semantics.
///
/// When [knownDefect] is null, `maxDelta` must stay `<= tolerance`.
/// When [knownDefect] is non-null, `maxDelta` must remain `> tolerance`,
/// proving the defect still reproduces until fixed and locked permanently.
Future<double> expectStableRects(
  WidgetTester tester, {
  required Map<String, Finder> anchors,
  required Future<void> Function() action,
  double tolerance = 0.5,
  String? knownDefect,
  List<Duration> sampleSteps = const [
    Duration(milliseconds: 50),
    Duration(milliseconds: 250),
  ],
}) async {
  assert(anchors.isNotEmpty, 'Provide at least one anchor Finder');
  final before = <String, Rect>{
    for (final entry in anchors.entries) entry.key: tester.getRect(entry.value),
  };

  var maxDelta = 0.0;
  var worst = 'none';

  void sample(String label) {
    for (final entry in anchors.entries) {
      final prev = before[entry.key]!;
      final next = tester.getRect(entry.value);
      final delta = _maxEdgeDelta(prev, next);
      if (delta > maxDelta) {
        maxDelta = delta;
        worst =
            '${entry.key} @ $label: $prev -> $next '
            '(delta=${delta.toStringAsFixed(2)}dp)';
      }
    }
  }

  await action();
  await tester.pump();
  sample('frame+0');
  for (final step in sampleSteps) {
    await tester.pump(step);
    sample('+${step.inMilliseconds}ms');
  }
  for (var i = 0; i < 10 && tester.binding.hasScheduledFrame; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    sample('settle#${i + 1}');
  }

  if (knownDefect == null) {
    expect(
      maxDelta,
      lessThanOrEqualTo(tolerance),
      reason: 'Layout shift exceeded ${tolerance}dp — $worst',
    );
  } else {
    expect(
      maxDelta,
      greaterThan(tolerance),
      reason:
          'Known defect ($knownDefect) no longer reproduces '
          '(maxDelta=${maxDelta.toStringAsFixed(2)} <= $tolerance) — '
          'remove knownDefect to lock this fix permanently!',
    );
  }
  return maxDelta;
}
