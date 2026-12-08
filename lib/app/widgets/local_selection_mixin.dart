import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../haptics/app_haptics.dart';
import '../layout/input_modality.dart';
import '../motion/removal.dart';

/// Shared page-local multi-selection state for management lists (watch-later,
/// history, download tasks): selection set, Shift+Click pointer range select,
/// Ctrl/Cmd+A shortcut gated by active route/ticker/pointer modality, and
/// [RemovalController] lifecycle.
mixin LocalSelectionMixin<W extends StatefulWidget, K> on State<W> {
  bool _managing = false;
  final Set<K> _selected = <K>{};
  K? _lastToggledKey;
  final RemovalController removals = RemovalController();
  ValueListenable<TickerModeData>? tickerMode;
  ModalRoute<dynamic>? currentRoute;

  bool get managing => _managing;
  Set<K> get selectedKeys => _selected;

  /// Invoked on pointer Ctrl/Cmd+A while [managing] is active. Return `true`
  /// when the shortcut was handled.
  bool onSelectAllShortcut() => false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onSelectionKeyEvent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    tickerMode = TickerMode.getValuesNotifier(context);
    currentRoute = ModalRoute.of(context);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onSelectionKeyEvent);
    removals.dispose();
    super.dispose();
  }

  bool _onSelectionKeyEvent(KeyEvent event) {
    if (!mounted || !_managing || event is! KeyDownEvent) return false;
    if (!(tickerMode?.value.enabled ?? true) ||
        !(currentRoute?.isCurrent ?? true)) {
      return false;
    }
    if (isTextEditingFocused() || !isPointerInput(context)) return false;
    final kbd = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyA &&
        (kbd.isControlPressed || kbd.isMetaPressed) &&
        !kbd.isAltPressed) {
      return onSelectAllShortcut();
    }
    return false;
  }

  void enterManaging([K? initialKey]) {
    // Entering management mode is the explicit-vibration role (§5.6).
    AppHaptics.confirm();
    setState(() {
      _managing = true;
      if (initialKey != null) {
        _selected.add(initialKey);
        _lastToggledKey = initialKey;
      }
    });
  }

  void exitManaging() => setState(clearSelectionState);

  /// Resets selection state without triggering a standalone `setState`.
  void clearSelectionState() {
    _managing = false;
    _selected.clear();
    _lastToggledKey = null;
  }

  void retainSelectedWhere(bool Function(K key) keep) {
    _selected.removeWhere((key) => !keep(key));
    if (_lastToggledKey case final last? when !keep(last)) {
      _lastToggledKey = null;
    }
  }

  void toggleSelected(K key) {
    AppHaptics.select();
    setState(() {
      if (!_selected.remove(key)) _selected.add(key);
      _lastToggledKey = key;
    });
  }

  void handleItemToggle(K key, List<K> orderedKeys) {
    if (isPointerInput(context) &&
        HardwareKeyboard.instance.isShiftPressed &&
        _lastToggledKey != null) {
      final start = orderedKeys.indexOf(_lastToggledKey as K);
      final end = orderedKeys.indexOf(key);
      if (start >= 0 && end >= 0) {
        final lo = math.min(start, end);
        final hi = math.max(start, end);
        AppHaptics.select();
        setState(() {
          _selected.addAll(orderedKeys.sublist(lo, hi + 1));
          _lastToggledKey = key;
        });
        return;
      }
    }
    toggleSelected(key);
  }

  void selectAllKeys(Iterable<K> keys) {
    AppHaptics.select();
    setState(() => _selected.addAll(keys));
  }
}
