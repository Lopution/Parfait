import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import 'parfait_tab_bar.dart';

/// Pure-widgets non-Material swipeable tab page view paired with
/// [ParfaitTabController] or [DefaultParfaitTabController] (`0` `material_ui`).
class ParfaitTabBarView extends StatefulWidget {
  const ParfaitTabBarView({
    super.key,
    required this.children,
    this.controller,
    this.physics,
    this.clipBehavior = Clip.hardEdge,
  });

  final List<Widget> children;
  final ParfaitTabController? controller;
  final ScrollPhysics? physics;
  final Clip clipBehavior;

  @override
  State<ParfaitTabBarView> createState() => _ParfaitTabBarViewState();
}

class _ParfaitTabBarViewState extends State<ParfaitTabBarView> {
  ParfaitTabController? _controller;
  PageController? _pageController;
  int _currentIndex = 0;
  int _warpUnderwayCount = 0;
  bool _syncingFromScroll = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateController();
  }

  @override
  void didUpdateWidget(ParfaitTabBarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _updateController();
    }
  }

  void _updateController() {
    final next =
        widget.controller ?? DefaultParfaitTabController.maybeOf(context);
    if (identical(next, _controller)) return;
    _controller?.removeListener(_handleControllerChange);
    _controller = next;
    _currentIndex = _controller?.index ?? 0;
    _pageController?.dispose();
    _pageController = PageController(initialPage: _currentIndex);
    _controller?.addListener(_handleControllerChange);
  }

  void _handleControllerChange() {
    final controller = _controller;
    final pageController = _pageController;
    if (controller == null || pageController == null) return;
    if (_syncingFromScroll) return;
    if (controller.index == _currentIndex) return;
    final previousIndex = _currentIndex;
    _currentIndex = controller.index;
    if (!pageController.hasClients) return;
    final duration = MotionTokens.resolve(context, MotionTokens.spatial);
    _warpUnderwayCount += 1;
    // Jump directly when skipping non-adjacent tabs so intermediate tabs do
    // not mount, trigger network loads, or lock themselves alive mid-sweep.
    if (duration == Duration.zero ||
        (_currentIndex - previousIndex).abs() > 1) {
      pageController.jumpToPage(_currentIndex);
      _warpUnderwayCount = math.max(0, _warpUnderwayCount - 1);
    } else {
      unawaited(
        pageController
            .animateToPage(
              _currentIndex,
              duration: duration,
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              _warpUnderwayCount = math.max(0, _warpUnderwayCount - 1);
            }),
      );
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (_warpUnderwayCount > 0 || notification.depth != 0) return false;
    final controller = _controller;
    final pageController = _pageController;
    if (controller == null || pageController == null || controller.length < 2) {
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      final page = pageController.page;
      if (page == null) return false;
      final rounded = page.round().clamp(0, controller.length - 1);
      if (rounded != _currentIndex && !controller.indexIsChanging) {
        _currentIndex = rounded;
        _syncingFromScroll = true;
        controller.index = rounded;
        _syncingFromScroll = false;
      }
      if (!controller.indexIsChanging) {
        controller.offset = (page - controller.index).clamp(-1.0, 1.0);
      }
    } else if (notification is ScrollEndNotification) {
      final page = pageController.page?.round().clamp(0, controller.length - 1);
      if (page != null && page != controller.index) {
        _currentIndex = page;
        _syncingFromScroll = true;
        controller.index = page;
        _syncingFromScroll = false;
      }
      if (!controller.indexIsChanging && controller.offset != 0.0) {
        controller.offset = 0.0;
      }
    }
    return false;
  }

  @override
  void dispose() {
    _controller?.removeListener(_handleControllerChange);
    _pageController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: PageView(
        controller: _pageController,
        physics: widget.physics,
        clipBehavior: widget.clipBehavior,
        children: widget.children,
      ),
    );
  }
}
