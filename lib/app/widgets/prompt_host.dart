import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/logging/crash_log.dart';
import '../../core/platform/accessibility.dart';
import '../layout/form_factor.dart';
import '../motion/hero_chrome.dart' show DirectFadeTransition;
import '../motion/motion_tokens.dart';
import '../ui/overlays/parfait_banner.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'prompt_anchor.dart';

export '../ui/overlays/parfait_banner.dart' show PromptKind;

/// Dwell time of a prompt without an explicit duration (Material's
/// SnackBar default), before the system's accessibility scaling.
const defaultPromptDuration = Duration(seconds: 4);

/// The single button a prompt may carry.
@immutable
class PromptAction {
  const PromptAction({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

/// The app's one surface for transient messages, installed once in
/// `MaterialApp.builder` above every navigator.
///
/// One host instead of a messenger per branch: a prompt outlives the page
/// that raised it, rests above the bottom chrome actually on screen
/// ([PromptAnchor]), and makes room for the keyboard. Dwell time follows the
/// system's "time to take action" setting; an action pins the prompt only
/// while TalkBack explores by touch. On desktop (`FormFactor.pc`), explicit
/// `stack: true` prompts stack cleanly in the top-right corner (`<= 3`).
/// Callers go through `showAppSnackBar`.
class PromptHost extends StatefulWidget {
  const PromptHost({
    super.key,
    required this.accessibility,
    required this.child,
  });

  /// Source of the system's recommended dwell time.
  final AppAccessibility accessibility;

  final Widget child;

  /// The prompt on screen, for tests to find it.
  @visibleForTesting
  static const promptKey = ValueKey<String>('PromptHost.prompt');

  /// The host above [context]. Throws when there is none: a prompt that
  /// silently goes nowhere hides a broken tree.
  static PromptHostState of(BuildContext context) {
    final host = maybeOf(context);
    if (host == null) {
      throw FlutterError.fromParts([
        ErrorSummary('PromptHost.of() called without a PromptHost above.'),
        ErrorDescription(
          'The app installs one in MaterialApp.builder; a test that shows '
          'prompts must install one too.',
        ),
        context.describeElement('The context used was'),
      ]);
    }
    return host;
  }

  static PromptHostState? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PromptHostScope>()?.host;

  @override
  State<PromptHost> createState() => PromptHostState();
}

class PromptHostState extends State<PromptHost>
    with SingleTickerProviderStateMixin {
  static const _maxStacked = 3;

  final _anchors = PromptAnchors();
  final _cover = _ModalCover();
  final _queue = Queue<_Prompt>();
  final _stacked = <_StackedPrompt>[];
  late final AnimationController _presence = AnimationController(vsync: this)
    ..addStatusListener(_onPresenceStatus);
  late final Animation<Offset> _slide = _presence.drive(
    Tween<Offset>(
      begin: const Offset(0, 0.14),
      end: Offset.zero,
    ).chain(CurveTween(curve: MotionTokens.promptScaleCurve)),
  );
  _Prompt? _current;
  Timer? _dwell;
  bool _touchExploration = false;

  /// Shows [message] for [duration], scaled by the system's accessibility
  /// timeout. By default it replaces whatever is showing and drops queued
  /// prompts; [replaceCurrent] false queues it behind them instead, for
  /// messages that report ordered steps. On desktop (`FormFactor.pc`), setting
  /// [stack] true displays up to 3 concurrent banners in the top-right corner.
  VoidCallback show(
    String message, {
    Duration duration = defaultPromptDuration,
    PromptAction? action,
    bool replaceCurrent = true,
    PromptKind kind = PromptKind.info,
    bool stack = false,
  }) {
    final prompt = _Prompt(
      seq: _cover.nextSeq(),
      message: message,
      duration: duration,
      action: action,
      kind: kind,
      persist: action != null && _touchExploration,
    );

    if (stack && mounted && FormFactor.of(context) == FormFactor.pc) {
      return _showStacked(prompt);
    }

    if (replaceCurrent) _queue.clear();
    _queue.add(prompt);
    final current = _current;
    if (current == null) {
      _showNext();
    } else if (replaceCurrent) {
      _hide(current);
    }
    return () {
      if (mounted && !_queue.remove(prompt)) _hide(prompt);
    };
  }

  VoidCallback _showStacked(_Prompt prompt) {
    final entry = _StackedPrompt(prompt);
    setState(() {
      while (_stacked.length >= _maxStacked) {
        final evicted = _stacked.removeAt(0);
        evicted.timer?.cancel();
      }
      _stacked.add(entry);
    });
    if (!prompt.persist) {
      entry.timer = Timer(prompt.duration, () => _dismissStacked(entry));
    }
    return () {
      if (mounted) _dismissStacked(entry);
    };
  }

  void _dismissStacked(_StackedPrompt entry) {
    entry.timer?.cancel();
    entry.timer = null;
    if (!_stacked.contains(entry)) return;
    setState(() => _stacked.remove(entry));
  }

  void _runStackedAction(_StackedPrompt entry) {
    if (entry.prompt.actionTriggered) return;
    setState(() => entry.prompt.actionTriggered = true);
    entry.prompt.action!.onPressed();
    _dismissStacked(entry);
  }

  /// Hides the prompt on screen; the next queued one follows.
  void hideCurrent() {
    final current = _current;
    if (current != null) _hide(current);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchExploration = MediaQuery.accessibleNavigationOf(context);
    Duration resolve(Duration base) =>
        _touchExploration ? Duration.zero : MotionTokens.resolve(context, base);
    _presence
      ..duration = resolve(MotionTokens.promptEnter)
      ..reverseDuration = resolve(MotionTokens.stateFade);
  }

  @override
  void dispose() {
    _dwell?.cancel();
    for (final entry in _stacked) {
      entry.timer?.cancel();
    }
    _stacked.clear();
    _presence.dispose();
    _anchors.dispose();
    _cover.dispose();
    super.dispose();
  }

  void _showNext() {
    _dwell?.cancel();
    _dwell = null;
    final next = _queue.isEmpty ? null : _queue.removeFirst();
    _cover.setPromptSeq(next?.seq ?? 0);
    setState(() => _current = next);
    if (next == null) return;
    unawaited(_resolveTimeout(next));
    _presence.forward(from: 0);
  }

  void _hide(_Prompt prompt) {
    if (!identical(prompt, _current) || prompt.hiding) return;
    prompt.hiding = true;
    _dwell?.cancel();
    _dwell = null;
    if (_presence.isDismissed) {
      _showNext();
    } else {
      _presence.reverse();
    }
  }

  void _onPresenceStatus(AnimationStatus status) {
    final current = _current;
    if (current == null) return;
    if (status.isCompleted && !current.hiding) {
      _startDwell(current);
    } else if (status.isDismissed && current.hiding) {
      _showNext();
    }
  }

  void _startDwell(_Prompt prompt) {
    if (prompt.persist) return;
    _dwell?.cancel();
    _dwell = Timer(prompt.duration, () {
      final extra = (prompt.timeout ?? prompt.duration) - prompt.duration;
      if (extra > Duration.zero) {
        _dwell = Timer(extra, () => _hide(prompt));
      } else {
        _hide(prompt);
      }
    });
  }

  Future<void> _resolveTimeout(_Prompt prompt) async {
    final flags =
        AppAccessibility.contentText |
        (prompt.action == null ? 0 : AppAccessibility.contentControls);
    try {
      final ms = await widget.accessibility.recommendedTimeoutMillis(
        prompt.duration.inMilliseconds,
        flags,
      );
      prompt.timeout = Duration(milliseconds: ms);
    } on Object catch (error, stack) {
      CrashLog.record(error, stack);
    }
  }

  void _runAction(_Prompt prompt) {
    if (prompt.actionTriggered) return;
    setState(() => prompt.actionTriggered = true);
    prompt.action!.onPressed();
    _hide(prompt);
  }

  void _onSwiped(_Prompt prompt) {
    if (!identical(prompt, _current)) return;
    prompt.hiding = true;
    _presence.value = 0;
  }

  @override
  Widget build(BuildContext context) {
    final prompt = _current;
    return _PromptHostScope(
      host: this,
      child: PromptAnchorScope(
        anchors: _anchors,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (_stacked.isNotEmpty)
              ParfaitBannerStack(
                safePadding: MediaQuery.paddingOf(context),
                children: [
                  for (final entry in _stacked)
                    ParfaitBannerCard(
                      key: ObjectKey(entry.prompt),
                      message: entry.prompt.message,
                      kind: entry.prompt.kind,
                      actionLabel: entry.prompt.action?.label,
                      actionDisabled: entry.prompt.actionTriggered,
                      onAction: entry.prompt.action == null
                          ? null
                          : () => _runStackedAction(entry),
                      onDismiss: () => _dismissStacked(entry),
                      onSwiped: () => _dismissStacked(entry),
                      dismissDirection: DismissDirection.endToStart,
                      dismissKey: ObjectKey(entry.prompt),
                      compact: true,
                    ),
                ],
              ),
            if (prompt != null)
              Positioned.fill(
                child: Builder(
                  builder: (context) => CustomSingleChildLayout(
                    delegate: _PromptLayout(
                      anchors: _anchors,
                      padding: MediaQuery.paddingOf(context),
                      viewInsets: MediaQuery.viewInsetsOf(context),
                      textDirection: Directionality.of(context),
                    ),
                    child: _CoveredByModals(
                      cover: _cover,
                      child: DirectFadeTransition(
                        opacity: _presence,
                        // Pure translation keeps the OpacityLayer's pixel size
                        // constant across frames (ScaleTransition inside
                        // FadeTransition misses Impeller's render-target pool
                        // on every frame, triggering kgsl_sharedmem_alloc).
                        child: SlideTransition(
                          position: _slide,
                          child: ParfaitBannerCard(
                            promptKey: PromptHost.promptKey,
                            dismissKey: ObjectKey(prompt),
                            message: prompt.message,
                            kind: prompt.kind,
                            actionLabel: prompt.action?.label,
                            actionDisabled: prompt.actionTriggered,
                            onAction: prompt.action == null
                                ? null
                                : () => _runAction(prompt),
                            onDismiss: () => _hide(prompt),
                            onSwiped: () => _onSwiped(prompt),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StackedPrompt {
  _StackedPrompt(this.prompt);

  final _Prompt prompt;
  Timer? timer;
}

class _Prompt {
  _Prompt({
    required this.seq,
    required this.message,
    required this.duration,
    required this.action,
    required this.kind,
    required this.persist,
  });

  final int seq;
  final String message;
  final Duration duration;
  final PromptAction? action;
  final PromptKind kind;
  final bool persist;

  Duration? timeout;
  bool hiding = false;
  bool actionTriggered = false;
}

class _PromptHostScope extends InheritedWidget {
  const _PromptHostScope({required this.host, required super.child});

  final PromptHostState host;

  @override
  bool updateShouldNotify(_PromptHostScope oldWidget) =>
      !identical(host, oldWidget.host);
}

class _PromptLayout extends SingleChildLayoutDelegate {
  _PromptLayout({
    required this.anchors,
    required this.padding,
    required this.viewInsets,
    required this.textDirection,
  }) : super(relayout: anchors);

  static const _maxWidth = 600.0;
  static const _margin = ParfaitSpacing.lg;

  final PromptAnchors anchors;
  final EdgeInsets padding;
  final EdgeInsets viewInsets;
  final TextDirection textDirection;

  double get _left => math.max(
    padding.left,
    textDirection == TextDirection.ltr ? anchors.startExtent : 0,
  );

  double get _right => math.max(
    padding.right,
    textDirection == TextDirection.rtl ? anchors.startExtent : 0,
  );

  double get _bottom =>
      math.max(anchors.extent, math.max(padding.bottom, viewInsets.bottom)) +
      _margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.min(
      _maxWidth,
      constraints.maxWidth - _left - _right - 2 * _margin,
    );
    return BoxConstraints.tightFor(width: math.max(0, width)).copyWith(
      minHeight: 0,
      maxHeight: math.max(
        0,
        constraints.maxHeight - _bottom - padding.top - _margin,
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final room = size.width - _left - _right;
    return Offset(
      _left + (room - childSize.width) / 2,
      size.height - _bottom - childSize.height,
    );
  }

  @override
  bool shouldRelayout(_PromptLayout oldDelegate) =>
      !identical(anchors, oldDelegate.anchors) ||
      padding != oldDelegate.padding ||
      viewInsets != oldDelegate.viewInsets ||
      textDirection != oldDelegate.textDirection;
}

class _ModalCover extends Animation<double>
    with
        AnimationEagerListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  final _modals = <({Animation<double> animation, int seq})>[];
  int _seq = 0;
  int _activePromptSeq = 0;
  AnimationStatus _lastStatus = AnimationStatus.completed;

  int nextSeq() => ++_seq;

  void setPromptSeq(int seq) {
    if (_activePromptSeq == seq) return;
    _activePromptSeq = seq;
    _changed();
  }

  void add(Animation<double> modal) {
    _modals.add((animation: modal, seq: ++_seq));
    modal.addListener(_changed);
    _changed();
  }

  void replace(Animation<double> previous, Animation<double> next) {
    final index = _modals.indexWhere((m) => identical(m.animation, previous));
    if (index < 0) {
      add(next);
      return;
    }
    final seq = _modals[index].seq;
    previous.removeListener(_changed);
    _modals[index] = (animation: next, seq: seq);
    next.addListener(_changed);
    _changed();
  }

  void remove(Animation<double> modal) {
    final index = _modals.indexWhere((m) => identical(m.animation, modal));
    if (index < 0) return;
    _modals.removeAt(index);
    modal.removeListener(_changed);
    _changed();
  }

  void _changed() {
    notifyListeners();
    final status = this.status;
    if (status != _lastStatus) {
      _lastStatus = status;
      notifyStatusListeners(status);
    }
  }

  @override
  double get value {
    var covered = 0.0;
    for (final modal in _modals) {
      if (modal.seq > _activePromptSeq) {
        covered = math.max(covered, modal.animation.value);
      }
    }
    return 1 - covered;
  }

  @override
  AnimationStatus get status => switch (value) {
    1.0 => AnimationStatus.completed,
    0.0 => AnimationStatus.dismissed,
    _ => AnimationStatus.forward,
  };

  @override
  void dispose() {
    for (final modal in _modals) {
      modal.animation.removeListener(_changed);
    }
    _modals.clear();
    super.dispose();
  }
}

class _CoveredByModals extends StatelessWidget {
  const _CoveredByModals({required this.cover, required this.child});

  final Animation<double> cover;
  final Widget child;

  @override
  Widget build(BuildContext context) => DirectFadeTransition(
    opacity: cover,
    child: _CoverHitGate(cover: cover, child: child),
  );
}

class _CoverHitGate extends SingleChildRenderObjectWidget {
  const _CoverHitGate({required this.cover, super.child});

  final Animation<double> cover;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCoverHitGate(cover);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCoverHitGate renderObject,
  ) => renderObject.cover = cover;
}

class _RenderCoverHitGate extends RenderProxyBox {
  _RenderCoverHitGate(this.cover);

  Animation<double> cover;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      cover.value == 1 && super.hitTest(result, position: position);
}

/// Marks a modal surface that must cover prompts.
class PromptCover extends StatefulWidget {
  const PromptCover({super.key, required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<PromptCover> createState() => _PromptCoverState();
}

class _PromptCoverState extends State<PromptCover> {
  _ModalCover? _cover;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cover = PromptHost.maybeOf(context)?._cover;
    if (identical(cover, _cover)) return;
    _cover?.remove(widget.animation);
    _cover = cover?..add(widget.animation);
  }

  @override
  void didUpdateWidget(PromptCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.animation, widget.animation)) return;
    _cover?.replace(oldWidget.animation, widget.animation);
  }

  @override
  void dispose() {
    _cover?.remove(widget.animation);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
