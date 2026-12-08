import 'dart:async';
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';

import '../../core/navigation/home_destination.dart';
import '../layout/input_modality.dart';
import '../layout/window_layout_spec.dart';
import '../pull_to_refresh.dart';
import '../widgets/feed/feed_selection.dart';
import '../window/desktop_close_dispatcher.dart';
import '../window/desktop_workspace_tabs.dart';
import 'forward_history.dart';
import 'keyboard_shortcuts_sheet.dart';
import 'route_facade.dart' show stackRootOf;

const _navigationCommandsChannel = MethodChannel('parfait/navigation_commands');

final _modifierLogicalKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight,
  LogicalKeyboardKey.altLeft,
  LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.metaLeft,
  LogicalKeyboardKey.metaRight,
};

const _overlayRoots = <String>['/me', '/reverse-image', '/downloads'];

bool _isContextOnScreen(BuildContext context) =>
    isRenderBoxVisibleOnScreen(context);

/// Marks a visible search entry (`SearchFieldButton` / narrow header icon) so
/// `Ctrl/Cmd+F` and `/` trigger it directly when on screen.
class SearchShortcutAnchor extends StatefulWidget {
  const SearchShortcutAnchor({
    super.key,
    required this.onTrigger,
    required this.child,
  });

  final VoidCallback onTrigger;
  final Widget child;

  /// Invokes the most recently mounted on-screen [SearchShortcutAnchor].
  static bool triggerActive() => _SearchShortcutAnchorState.triggerActive();

  @override
  State<SearchShortcutAnchor> createState() => _SearchShortcutAnchorState();
}

class _SearchShortcutAnchorState extends State<SearchShortcutAnchor> {
  static final List<_SearchShortcutAnchorState> _anchors = [];

  static bool triggerActive() {
    for (var i = _anchors.length - 1; i >= 0; i--) {
      final anchor = _anchors[i];
      if (anchor.mounted && _isContextOnScreen(anchor.context)) {
        anchor.widget.onTrigger();
        return true;
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _anchors.add(this);
  }

  @override
  void dispose() {
    _anchors.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

const _digitKeys = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
];

/// Global keyboard, mouse-back, navigation-command, and pointer-modality host
/// sitting inside `AppChrome` above `Router`.
///
/// * **Back:** `Escape` (unfocuses an `EditableText` first; otherwise pops via
///   `router`), `Alt+ArrowLeft` (Windows/Linux), `Cmd+[` (macOS/iOS), mouse back
///   button (`kBackMouseButton`), and `MethodChannel('parfait/navigation_commands')`
///   `'back'` calls from Windows `WM_APPCOMMAND`.
/// * **Search:** `Ctrl/Cmd+F`, `Ctrl/Cmd+K`, and `/` when not editing text.
/// * **Navigation & Shell:** `Ctrl/Cmd+,` (settings), `Ctrl/Cmd+1..5` (home tabs),
///   and `Ctrl/Cmd+B` (toggle rail when expandable).
/// * **Refresh:** `F5` and `Ctrl/Cmd+R` when not editing text, triggering the
///   active [PullToRefresh].
/// * **Focus-loss modifier guard:** clears stale modifier keys when window
///   or app focus is lost and re-syncs when regained.
class KeyboardBack extends StatefulWidget {
  const KeyboardBack({
    super.key,
    required this.router,
    this.destinations = HomeDestination.values,
    this.onToggleRail,
    required this.child,
  });

  final GoRouter router;
  final List<HomeDestination> destinations;
  final VoidCallback? onToggleRail;
  final Widget child;

  @override
  State<KeyboardBack> createState() => _KeyboardBackState();
}

class _KeyboardBackState extends State<KeyboardBack>
    with WidgetsBindingObserver {
  static Future<Object?> Function(MethodCall)? _activeChannelHandler;
  Future<Object?> Function(MethodCall)? _registeredHandler;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final handler = _handleNavigationCommand;
    _registeredHandler = handler;
    _activeChannelHandler = handler;
    _navigationCommandsChannel.setMethodCallHandler(handler);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(_activeChannelHandler, _registeredHandler)) {
      _activeChannelHandler = null;
      _navigationCommandsChannel.setMethodCallHandler(null);
    }
    _registeredHandler = null;
    super.dispose();
  }

  static const _hardwareNavDebounce = Duration(milliseconds: 120);

  final Set<int> _heldBackPointers = <int>{};
  final Set<int> _heldForwardPointers = <int>{};

  final _pointerNav = _NavStamp();
  final _channelNav = _NavStamp();

  ForwardHistoryStack get _history =>
      ForwardHistoryStack.ofRouter(widget.router);

  bool _isPointerHeldForDirection(String direction) => switch (direction) {
    'back' => _heldBackPointers.isNotEmpty,
    'forward' => _heldForwardPointers.isNotEmpty,
    _ => false,
  };

  bool _shouldSuppressCrossSource(
    String direction, {
    required bool fromChannel,
  }) {
    final now = DateTime.now();
    final gen = _history.pushGeneration;
    if (fromChannel && _isPointerHeldForDirection(direction)) return true;
    final other = fromChannel ? _pointerNav : _channelNav;
    if (other.consumeMatch(direction, gen, now, _hardwareNavDebounce)) {
      return true;
    }
    (fromChannel ? _channelNav : _pointerNav).record(direction, gen, now);
    return false;
  }

  Future<bool> _dispatchBackNavigation() => _popRouteOrSecondary(widget.router);

  Future<bool> _dispatchForwardNavigation() {
    final tabs = DesktopWorkspaceTabsController.active;
    if (tabs != null && tabs.isOnSecondaryTab) {
      return Future<bool>.value(false);
    }
    return _history.goForward();
  }

  Future<Object?> _handleNavigationCommand(MethodCall call) async {
    switch (call.method) {
      case 'back':
        if (_shouldSuppressCrossSource('back', fromChannel: true)) {
          return true;
        }
        return await _dispatchBackNavigation();
      case 'forward':
        if (_shouldSuppressCrossSource('forward', fromChannel: true)) {
          final tabs = DesktopWorkspaceTabsController.active;
          return (tabs == null || !tabs.isOnSecondaryTab) &&
              _history.canGoForward;
        }
        final handled = await _dispatchForwardNavigation();
        if (handled) _channelNav.pushGen = _history.pushGeneration;
        return handled;
      default:
        return false;
    }
  }

  void _releasePressedModifiers() {
    final keyboard = HardwareKeyboard.instance;
    final pressed = keyboard.physicalKeysPressed.toList();
    final timeStamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    for (final physical in pressed) {
      final logical = keyboard.lookUpLayout(physical);
      if (logical == null || !_modifierLogicalKeys.contains(logical)) continue;
      keyboard.handleKeyEvent(
        KeyUpEvent(
          physicalKey: physical,
          logicalKey: logical,
          timeStamp: timeStamp,
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        HardwareKeyboard.instance.syncKeyboardState().ignore();
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _releasePressedModifiers();
    }
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    switch (event.state) {
      case ViewFocusState.focused:
        HardwareKeyboard.instance.syncKeyboardState().ignore();
      case ViewFocusState.unfocused:
        _releasePressedModifiers();
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if ((event.buttons & kBackMouseButton) != 0) {
      _heldBackPointers.add(event.pointer);
      if (_shouldSuppressCrossSource('back', fromChannel: false)) return;
      unawaited(_dispatchBackNavigation());
      return;
    }
    if ((event.buttons & kForwardMouseButton) != 0) {
      _heldForwardPointers.add(event.pointer);
      if (_shouldSuppressCrossSource('forward', fromChannel: false)) return;
      final tabs = DesktopWorkspaceTabsController.active;
      if ((tabs == null || !tabs.isOnSecondaryTab) && _history.canGoForward) {
        unawaited(_dispatchForwardNavigation());
        _pointerNav.pushGen = _history.pushGeneration;
      }
    }
  }

  void _handlePointerRelease(int pointer) {
    if (_heldBackPointers.remove(pointer)) {
      _pointerNav.record('back', _history.pushGeneration, DateTime.now());
    }
    if (_heldForwardPointers.remove(pointer)) {
      _pointerNav.record('forward', _history.pushGeneration, DateTime.now());
    }
  }

  @override
  Widget build(BuildContext context) {
    final platform = ParfaitTheme.platformOf(context);
    final isApple =
        platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
    SingleActivator primary(LogicalKeyboardKey key) =>
        SingleActivator(key, meta: isApple, control: !isApple);
    final destinations = widget.destinations;
    final digitCount = destinations.length < _digitKeys.length
        ? destinations.length
        : _digitKeys.length;
    final shortcuts = <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.escape): const _BackIntent(
        unfocusEditing: true,
      ),
      if (isApple) ...{
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
            const _BackIntent(unfocusEditing: false),
        const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true):
            const _CommandIntent(_ShortcutCommand.forward),
      } else ...{
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            const _BackIntent(unfocusEditing: false),
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            const _CommandIntent(_ShortcutCommand.forward),
      },
      primary(LogicalKeyboardKey.keyA): const _CommandIntent(
        _ShortcutCommand.selectAll,
      ),
      primary(LogicalKeyboardKey.keyF): const _CommandIntent(
        _ShortcutCommand.search,
      ),
      primary(LogicalKeyboardKey.keyK): const _CommandIntent(
        _ShortcutCommand.search,
      ),
      primary(LogicalKeyboardKey.keyR): const _CommandIntent(
        _ShortcutCommand.refresh,
      ),
      primary(LogicalKeyboardKey.comma): const _CommandIntent(
        _ShortcutCommand.openSettings,
      ),
      primary(LogicalKeyboardKey.keyB): const _CommandIntent(
        _ShortcutCommand.toggleRail,
      ),
      primary(LogicalKeyboardKey.slash): const _CommandIntent(
        _ShortcutCommand.showShortcuts,
      ),
      primary(LogicalKeyboardKey.keyW): const _CommandIntent(
        _ShortcutCommand.closeActive,
      ),
      for (var i = 0; i < digitCount; i++)
        primary(_digitKeys[i]): _GoHomeDestinationIntent(destinations[i]),
      const SingleActivator(LogicalKeyboardKey.tab, control: true):
          const _CycleWorkspaceTabIntent(delta: 1),
      const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true):
          const _CycleWorkspaceTabIntent(delta: -1),
      const SingleActivator(LogicalKeyboardKey.slash): const _CommandIntent(
        _ShortcutCommand.search,
      ),
      const SingleActivator(LogicalKeyboardKey.slash, shift: true):
          const _CommandIntent(_ShortcutCommand.showShortcuts),
      const SingleActivator(LogicalKeyboardKey.question): const _CommandIntent(
        _ShortcutCommand.showShortcuts,
      ),
      const SingleActivator(LogicalKeyboardKey.f5): const _CommandIntent(
        _ShortcutCommand.refresh,
      ),
    };

    final envPlatform = WindowEnvironmentOverride.maybeOf(
      context,
    )?.targetPlatform;
    final inheritedModality =
        InputModalityScope.maybeOf(context) ??
        (envPlatform != null ? defaultInputModalityFor(envPlatform) : null);

    return InputModalityScope(
      initialModality: inheritedModality,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handlePointerDown,
        onPointerUp: (event) => _handlePointerRelease(event.pointer),
        onPointerCancel: (event) => _handlePointerRelease(event.pointer),
        child: Shortcuts(
          shortcuts: shortcuts,
          child: Actions(
            actions: <Type, Action<Intent>>{
              _BackIntent: _BackAction(widget.router),
              _CommandIntent: _CommandAction(
                widget.router,
                onToggleRail: widget.onToggleRail,
                isMacOS: platform == TargetPlatform.macOS,
              ),
              _GoHomeDestinationIntent: _GoHomeDestinationAction(widget.router),
              _CycleWorkspaceTabIntent: _CycleWorkspaceTabAction(),
            },
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _NavStamp {
  String? dir;
  DateTime? at;
  int pushGen = -1;

  bool consumeMatch(
    String direction,
    int gen,
    DateTime now,
    Duration debounce,
  ) {
    if (dir == direction &&
        pushGen == gen &&
        at != null &&
        now.difference(at!) < debounce) {
      dir = null;
      at = null;
      return true;
    }
    return false;
  }

  void record(String direction, int gen, DateTime now) {
    dir = direction;
    pushGen = gen;
    at = now;
  }
}

enum _ShortcutCommand {
  forward,
  selectAll,
  search,
  refresh,
  openSettings,
  toggleRail,
  showShortcuts,
  closeActive,
}

class _CommandIntent extends Intent {
  const _CommandIntent(this.command);

  final _ShortcutCommand command;
}

class _BackIntent extends Intent {
  const _BackIntent({required this.unfocusEditing});

  final bool unfocusEditing;
}

class _GoHomeDestinationIntent extends Intent {
  const _GoHomeDestinationIntent(this.destination);

  final HomeDestination destination;
}

class _CycleWorkspaceTabIntent extends Intent {
  const _CycleWorkspaceTabIntent({required this.delta});

  final int delta;
}

Future<bool> _popRouteOrSecondary(GoRouter router) {
  final tabs = DesktopWorkspaceTabsController.active;
  if (tabs != null && tabs.isOnSecondaryTab) {
    if (tabs.hasSecondaryModalOverlay || tabs.canActiveSecondaryPop) {
      return tabs.popActiveSecondary();
    }
    if (hasModalOrRootOverlay(router)) {
      return router.routerDelegate.popRoute();
    }
    return Future<bool>.value(false);
  }
  return router.routerDelegate.popRoute();
}

BuildContext? _activeShortcutContext(
  GoRouter router, {
  bool includePrimaryFocus = false,
}) {
  final tabs = DesktopWorkspaceTabsController.active;
  return (tabs != null && tabs.isOnSecondaryTab
          ? tabs.activeSecondaryContext
          : null) ??
      (includePrimaryFocus ? primaryFocus?.context : null) ??
      router.routerDelegate.navigatorKey.currentContext;
}

class _BackAction extends Action<_BackIntent> {
  _BackAction(this.router);

  final GoRouter router;

  @override
  bool isEnabled(_BackIntent intent) =>
      intent.unfocusEditing || !isTextEditingFocused();

  @override
  Object? invoke(_BackIntent intent) {
    if (intent.unfocusEditing && isTextEditingFocused()) {
      primaryFocus!.unfocus();
      return null;
    }
    if (intent.unfocusEditing &&
        !hasModalOrRootOverlay(router) &&
        FeedSelectionAnchor.clearActiveSelection()) {
      return null;
    }
    final tabs = DesktopWorkspaceTabsController.active;
    if (tabs != null &&
        tabs.isOnSecondaryTab &&
        !tabs.hasSecondaryModalOverlay &&
        !tabs.canActiveSecondaryPop &&
        !hasModalOrRootOverlay(router)) {
      return null;
    }
    return _popRouteOrSecondary(router);
  }
}

/// Whether a modal route, popup, or non-shell root overlay (such as the
/// fullscreen image viewer) currently covers the branch stack.
///
/// Pass [checkFocusRoute] = `false` when calling during a widget `build`
/// method: inspecting `ModalRoute.of(primaryFocus.context)` registers an
/// inherited dependency on another element and throws if focus still points at
/// a widget being deactivated in the same frame.
bool hasModalOrRootOverlay(GoRouter router, {bool checkFocusRoute = true}) {
  if (ForwardHistoryStack.ofRouter(router).hasOpenModal) return true;
  if (checkFocusRoute) {
    final focusContext = primaryFocus?.context;
    if (focusContext != null && focusContext.mounted) {
      final focusRoute = ModalRoute.of(focusContext);
      if (focusRoute is PopupRoute ||
          (focusRoute != null &&
              !focusRoute.isFirst &&
              focusRoute.settings is! Page)) {
        return true;
      }
    }
  }
  final config = router.routerDelegate.currentConfiguration;
  final path = config.uri.path;
  // Root-navigator pushes inside a stack (e.g. fullscreen image viewers) sit
  // above the branch navigator and must not be bypassed by shell shortcuts.
  final lastMatch = config.lastOrNull;
  if (lastMatch != null &&
      lastMatch.route.parentNavigatorKey ==
          router.routerDelegate.navigatorKey &&
      !_overlayRoots.contains(path)) {
    return true;
  }
  return false;
}

bool _canUseShellShortcut(GoRouter router) =>
    !hasModalOrRootOverlay(router) &&
    stackRootOf(liveRouterUri(router).path) != null;

bool _canOpenSearchShortcut(GoRouter router) =>
    _canUseShellShortcut(router) &&
    !liveRouterUri(router).path.endsWith('/search/input');

class _CommandAction extends Action<_CommandIntent> {
  _CommandAction(this.router, {this.onToggleRail, required this.isMacOS});

  final GoRouter router;
  final VoidCallback? onToggleRail;
  final bool isMacOS;

  @override
  bool isEnabled(_CommandIntent intent) {
    if (isTextEditingFocused()) return false;
    return switch (intent.command) {
      _ShortcutCommand.forward =>
        !(DesktopWorkspaceTabsController.active?.isOnSecondaryTab ?? false) &&
            ForwardHistoryStack.ofRouter(router).canGoForward,
      _ShortcutCommand.selectAll =>
        !hasModalOrRootOverlay(router) && FeedSelectionAnchor.hasSelectableHost,
      _ShortcutCommand.search => _canOpenSearchShortcut(router),
      _ShortcutCommand.refresh => true,
      _ShortcutCommand.openSettings ||
      _ShortcutCommand.toggleRail => _canUseShellShortcut(router),
      _ShortcutCommand.showShortcuts => !hasModalOrRootOverlay(router),
      _ShortcutCommand.closeActive => canDismissDesktopOverlayOrTab(router),
    };
  }

  @override
  Object? invoke(_CommandIntent intent) {
    switch (intent.command) {
      case _ShortcutCommand.forward:
        return ForwardHistoryStack.ofRouter(router).goForward();
      case _ShortcutCommand.selectAll:
        FeedSelectionAnchor.selectAllActive();
      case _ShortcutCommand.search:
        if (!_canOpenSearchShortcut(router)) return null;
        DesktopWorkspaceTabsController.active?.selectTab(0);
        if (_SearchShortcutAnchorState.triggerActive()) return null;
        final root = stackRootOf(liveRouterUri(router).path);
        if (root == null) return null;
        final location = root == '/search'
            ? '/search/input'
            : '$root/search/input';
        unawaited(router.push<void>(location));
      case _ShortcutCommand.refresh:
        PullToRefresh.triggerActive(
          _activeShortcutContext(router, includePrimaryFocus: true),
        );
      case _ShortcutCommand.openSettings:
        DesktopWorkspaceTabsController.active?.selectTab(0);
        if (liveRouterUri(router).path != '/settings/all') {
          router.go('/settings/all');
        }
      case _ShortcutCommand.toggleRail:
        if (onToggleRail != null) {
          onToggleRail!.call();
          return null;
        }
        DesktopWorkspaceTabsController.active?.selectTab(0);
        // On FormFactor.pc the rail is fixed expanded (onToggleRail == null),
        // so Ctrl/Cmd+B opens Bookmarks instead of being a dead binding.
        if (liveRouterUri(router).toString() != '/settings/me?tab=bookmarks') {
          router.go('/settings/me?tab=bookmarks');
        }
      case _ShortcutCommand.showShortcuts:
        final nav = _activeShortcutContext(router);
        if (nav != null) unawaited(showKeyboardShortcutsSheet(nav));
      case _ShortcutCommand.closeActive:
        dispatchLayeredDesktopClose(router: router, isMacOS: isMacOS);
    }
    return null;
  }
}

class _GoHomeDestinationAction extends Action<_GoHomeDestinationIntent> {
  _GoHomeDestinationAction(this.router);

  final GoRouter router;

  @override
  bool isEnabled(_GoHomeDestinationIntent intent) =>
      !isTextEditingFocused() && _canUseShellShortcut(router);

  @override
  Object? invoke(_GoHomeDestinationIntent intent) {
    DesktopWorkspaceTabsController.active?.selectTab(0);
    ForwardHistoryStack.ofRouter(
      router,
    ).selectHomeDestination(intent.destination);
    return null;
  }
}

class _CycleWorkspaceTabAction extends Action<_CycleWorkspaceTabIntent> {
  @override
  bool isEnabled(_CycleWorkspaceTabIntent intent) =>
      !isTextEditingFocused() &&
      (DesktopWorkspaceTabsController.active?.hasSecondaryTabs ?? false);

  @override
  Object? invoke(_CycleWorkspaceTabIntent intent) {
    DesktopWorkspaceTabsController.active?.cycleTab(delta: intent.delta);
    return null;
  }
}
