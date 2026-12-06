import 'dart:async';

/// Cancels an active tick driver registered via [UgoiraTickStarter].
typedef UgoiraTickCancel = void Function();

/// Starts a frame-aligned tick source (e.g. a Flutter VSync `Ticker`) that
/// invokes [onTick] with the monotonic elapsed delta since the previous tick.
typedef UgoiraTickStarter =
    UgoiraTickCancel Function(void Function(Duration delta) onTick);

/// Monotonic, deadline-based Ugoira playback scheduler.
///
/// Production widgets inject a VSync [startTick] driver so frame advances align
/// with display refresh; headless callers fall back to a periodic timer. Tests
/// can disable [autoTick] and advance the exact timeline without sleeping. A
/// pause preserves the remaining time in the current frame; a visibility [stop]
/// suspends activity while preserving play intent.
class UgoiraScheduler {
  UgoiraScheduler({
    required List<Duration> delays,
    required void Function(int index) onFrame,
    this.autoTick = true,
    this.tickInterval = const Duration(milliseconds: 16),
    UgoiraTickStarter? startTick,
    int initialIndex = 0,
  }) : assert(delays.isNotEmpty),
       assert(tickInterval > Duration.zero),
       assert(initialIndex >= 0 && initialIndex < delays.length),
       _delays = List.unmodifiable(delays),
       _onFrame = onFrame,
       _startTick = startTick,
       _currentIndex = initialIndex,
       _remaining = delays[initialIndex] {
    if (delays.any((delay) => delay <= Duration.zero)) {
      throw ArgumentError.value(delays, 'delays', 'must all be positive');
    }
  }

  final List<Duration> _delays;
  final void Function(int index) _onFrame;
  final bool autoTick;
  final Duration tickInterval;
  final UgoiraTickStarter? _startTick;

  Timer? _timer;
  UgoiraTickCancel? _cancelTick;
  Stopwatch? _stopwatch;
  Duration _remaining;
  int _currentIndex;
  bool _isPlaying = false;
  bool _isActive = false;
  bool _disposed = false;

  int get currentIndex => _currentIndex;

  bool get isPlaying => _isPlaying;

  bool get isActive => _isActive;

  void play() {
    _ensureNotDisposed();
    _isPlaying = true;
    start();
  }

  void pause() {
    _ensureNotDisposed();
    _deactivate();
    _isPlaying = false;
  }

  /// Suspends ticking because the frame is not visible. The user intent to
  /// play is deliberately retained so [start] can resume it.
  void stop() {
    _ensureNotDisposed();
    _deactivate();
  }

  /// Suspends the active ticker without consuming the elapsed time that led
  /// to the current frame boundary. The current frame keeps its full delay,
  /// which lets a viewer wait for an asynchronously decoded frame without
  /// skipping the frame or immediately advancing again when it resumes.
  ///
  /// Unlike [stop], this is intended to be called from [onFrame] while the
  /// scheduler is dispatching a boundary. It deliberately preserves the
  /// user's play intent in [_isPlaying].
  void suspend() {
    _ensureNotDisposed();
    _stopTickDriver();
    _isActive = false;
    _remaining = _delays[_currentIndex];
  }

  /// Resumes a previously playing scheduler after visibility/lifecycle
  /// returns. A paused scheduler remains paused.
  void start() {
    _ensureNotDisposed();
    if (!_isPlaying || _isActive) return;
    _isActive = true;
    if (!autoTick) return;
    final startTick = _startTick;
    if (startTick != null) {
      _cancelTick = startTick((delta) {
        if (!_isActive) return;
        advance(delta);
      });
      return;
    }
    _stopwatch = Stopwatch()..start();
    _timer = Timer.periodic(tickInterval, (_) {
      final stopwatch = _stopwatch;
      if (stopwatch == null || !_isActive) return;
      final elapsed = stopwatch.elapsed;
      stopwatch.reset();
      advance(elapsed);
    });
  }

  /// Advances the playback timeline. A delayed ticker may cross multiple
  /// frame deadlines; each crossed deadline is applied in order, so a jank
  /// interval cannot accumulate recursive-delay drift.
  void advance(Duration elapsed) {
    _ensureNotDisposed();
    if (!_isPlaying || !_isActive || elapsed <= Duration.zero) return;
    _remaining -= elapsed;
    while (_remaining <= Duration.zero) {
      _currentIndex = (_currentIndex + 1) % _delays.length;
      _remaining += _delays[_currentIndex];
      _onFrame(_currentIndex);
      if (!_isPlaying || !_isActive) return;
    }
  }

  void dispose() {
    if (_disposed) return;
    _deactivate();
    _disposed = true;
  }

  void _deactivate() {
    if (_isActive && autoTick) {
      final stopwatch = _stopwatch;
      if (stopwatch != null) {
        final elapsed = stopwatch.elapsed;
        stopwatch.reset();
        advance(elapsed);
      }
    }
    _isActive = false;
    _stopTickDriver();
  }

  void _stopTickDriver() {
    final cancelTick = _cancelTick;
    _cancelTick = null;
    cancelTick?.call();
    _timer?.cancel();
    _timer = null;
    _stopwatch?.stop();
    _stopwatch = null;
  }

  void _ensureNotDisposed() {
    if (_disposed) throw StateError('ugoira scheduler is disposed');
  }
}
