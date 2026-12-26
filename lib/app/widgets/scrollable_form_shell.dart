import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../app/ui/chrome/parfait_scaffold.dart';
import '../../core/image/blurred_image.dart';

import '../layout/app_breakpoints.dart';
import '../layout/content_widths.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_spacing.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;
import 'ambient_wash.dart';
import 'app_top_bar.dart' show EmbeddedHeaderScope;
import 'replica_scaffold.dart';

/// Shared shell for form/onboarding-style pages: a scrollable,
/// width-capped column whose primary action stays reachable at any
/// viewport height.
///
/// Structure: `ReplicaScaffold` → `SingleChildScrollView` → `Center` →
/// `ConstrainedBox(maxWidth: contentMaxWidth, minHeight: viewport)` →
/// `Column(spaceBetween, stretch)`.
///
/// - Slots: [header] (top, scrolls with content), [content] (middle),
///   [primaryAction] (pinned to the bottom when content is shorter than
///   the viewport; flows right after content when it overflows),
///   [secondary] (optional affordance under the primary action).
/// - [contentMaxWidth] is a role-based content width (see
///   [ContentWidths]), not a breakpoint.
/// - On a short, wide window (`AppBreakpoints.useSideBySideForm`) the
///   header moves beside the form.
/// - [brandGlow] lights the page behind the header with the app icon's
///   own colour.
///
/// Consumers: onboarding welcome/language pages and the login page.
class ScrollableFormShell extends StatelessWidget {
  const ScrollableFormShell({
    super.key,
    required this.header,
    required this.content,
    required this.primaryAction,
    this.secondary,
    this.contentMaxWidth = ContentWidths.form,
    this.primaryActionMaxWidth,
    this.title,
    this.actions,
    this.brandGlow = false,
  });

  static const double _centeredSingleActionMaxWidth = 320;

  /// Top slot — brand lockup or page heading. Scrolls with the content.
  final Widget header;

  /// Middle slot — the form or option list body.
  final Widget content;

  /// Bottom-anchored primary action. When the content is shorter than the
  /// viewport it pins to the bottom edge on a compact window, and centres
  /// with the rest of the group on a large one; on short viewports it
  /// flows after the content so it always remains reachable by scrolling.
  final Widget primaryAction;

  /// Optional secondary affordance rendered under [primaryAction]
  /// (e.g. a secondary sign-in choice).
  final Widget? secondary;

  /// Role-based content width cap — a `ContentWidths` role constant, not
  /// a breakpoint. Defaults to [ContentWidths.form].
  final double contentMaxWidth;

  /// Optional width cap for [primaryAction]. When null and centered on a wide
  /// surface, single non-row primary actions cap at 320dp instead of
  /// stretching across [contentMaxWidth].
  final double? primaryActionMaxWidth;

  /// AppBar title forwarded to [ReplicaScaffold].
  final Widget? title;

  /// AppBar actions forwarded to [ReplicaScaffold].
  final List<Widget>? actions;

  /// The first-run pages' backdrop (THEME-19): the app icon's ambient
  /// light glowing behind the header.
  final bool brandGlow;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final media = MediaQuery.of(context);
      final canPop = Navigator.of(context).canPop();
      final desktopOwned =
          DesktopCommandBarScope.isActiveOf(context) &&
          !EmbeddedHeaderScope.isActiveOf(context);
      final showBack = !desktopOwned && canPop;
      final hasActions = actions != null && actions!.isNotEmpty;
      final showTopBar = title != null || hasActions || showBack;

      final topSafe = media.padding.top;
      final topBarTotal = showTopBar ? topSafe + 56.0 : topSafe;
      final bottomInset = math.max(
        media.padding.bottom,
        media.viewInsets.bottom,
      );
      final bottomSafe = showTopBar
          ? 0.0
          : math.max(0.0, media.padding.bottom - media.viewInsets.bottom);

      // Subtract actual top chrome/status inset and bottom safe/IME inset so
      // `_minColumnHeight` matches the real scrollable viewport height and
      // never overflows past the bottom home indicator (P0-8).
      final bodyMaxHeight = math.max(
        0.0,
        constraints.maxHeight - topBarTotal - bottomInset,
      );
      final bodyMinHeight = math.max(
        0.0,
        math.min(
          constraints.minHeight - topBarTotal - bottomInset,
          bodyMaxHeight,
        ),
      );
      final bodyConstraints = constraints.copyWith(
        minHeight: bodyMinHeight,
        maxHeight: bodyMaxHeight,
      );
      final beside = AppBreakpoints.useSideBySideForm(bodyConstraints.biggest);
      final centered =
          !beside && bodyConstraints.maxWidth >= AppBreakpoints.expanded;
      final form = beside
          ? _sideBySide(bodyConstraints, bottomSafe: bottomSafe)
          : _stacked(
              bodyConstraints,
              bottomSafe: bottomSafe,
              centered: centered,
            );
      if (showTopBar) {
        final body = !brandGlow
            ? form
            : Stack(
                fit: StackFit.expand,
                children: [
                  _BrandGlow(
                    beside: beside,
                    centered: centered,
                    maxExtent: contentMaxWidth,
                  ),
                  form,
                ],
              );
        return ReplicaScaffold(
          title: title,
          actions: actions,
          // Untitled centered forms anchor back chrome to the window top-left
          // instead of floating over the centered column; side-by-side forms
          // also skip the centered inset.
          contentWidth: (beside || title == null) ? null : contentMaxWidth,
          child: body,
        );
      }
      final safeForm = SafeArea(top: true, bottom: false, child: form);
      return ParfaitScaffold(
        body: !brandGlow
            ? safeForm
            : Stack(
                fit: StackFit.expand,
                children: [
                  _BrandGlow(
                    beside: beside,
                    centered: centered,
                    maxExtent: contentMaxWidth,
                  ),
                  safeForm,
                ],
              ),
      );
    },
  );

  /// Proportional horizontal padding, capped so ultra-wide surfaces stop
  /// growing margins.
  static double _horizontalPadding(double width) =>
      (width * .1).clamp(24.0, 48.0);

  /// The viewport less the vertical padding: the floor that lets
  /// spaceBetween pin the action slot to the bottom.
  static double _minColumnHeight(double height) =>
      (height - 2 * ParfaitSpacing.xl).clamp(0.0, double.infinity);

  Widget _stacked(
    BoxConstraints constraints, {
    required double bottomSafe,
    required bool centered,
  }) {
    final horizontal = _horizontalPadding(constraints.maxWidth);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        ParfaitSpacing.xl,
        horizontal,
        ParfaitSpacing.xl + bottomSafe,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: contentMaxWidth,
            minHeight: _minColumnHeight(constraints.maxHeight),
          ),
          // On a large window header, form and action read as one group,
          // centred instead of pinned to the window's two edges (C7); the
          // compact forms keep the action at the bottom, where a thumb
          // reaches it. A group taller than the window still scrolls.
          child: centered
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: ParfaitSpacing.xl),
                    content,
                    _actionColumn(gap: ParfaitSpacing.xl, centered: true),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: ParfaitSpacing.xxxl),
                        header,
                        const SizedBox(height: ParfaitSpacing.xxxl),
                        content,
                      ],
                    ),
                    _actionColumn(),
                  ],
                ),
        ),
      ),
    );
  }

  /// A short, wide window (a phone held sideways) has no room to stack the
  /// header above the form: the header takes the start half, the form and
  /// its action the end half, so the action is on the first screen.
  Widget _sideBySide(BoxConstraints constraints, {required double bottomSafe}) {
    final half = constraints.maxWidth / 2;
    final horizontal = _horizontalPadding(half);
    final padding = EdgeInsets.fromLTRB(
      horizontal,
      ParfaitSpacing.xl,
      horizontal,
      ParfaitSpacing.xl + bottomSafe,
    );
    return Row(
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(padding: padding, child: header),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: padding,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: contentMaxWidth,
                  minHeight: _minColumnHeight(constraints.maxHeight),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [content, _actionColumn()],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionColumn({
    double gap = ParfaitSpacing.xxxl,
    bool centered = false,
  }) {
    final capWidth = centered
        ? primaryActionMaxWidth ??
              (primaryAction is! Row ? _centeredSingleActionMaxWidth : null)
        : null;
    final resolvedPrimaryAction = capWidth == null
        ? primaryAction
        : Align(
            alignment: Alignment.center,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: capWidth),
              child: SizedBox(width: double.infinity, child: primaryAction),
            ),
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: gap),
        resolvedPrimaryAction,
        if (secondary != null) ...[
          const SizedBox(height: ParfaitSpacing.sm),
          secondary!,
        ],
        const SizedBox(height: ParfaitSpacing.xl),
      ],
    );
  }
}

/// The app icon through the ambient tone lock, blurred, fading out
/// radially into the page from where the header sits, and in from the
/// body's top edge so the bar above does not cut it. Opaque, like the page
/// under it.
class _BrandGlow extends StatelessWidget {
  const _BrandGlow({
    required this.beside,
    required this.centered,
    required this.maxExtent,
  });

  /// The header's place: beside the form, or above it.
  final bool beside;

  /// Whether the stacked form group is vertically centered on a wide window.
  final bool centered;

  /// The glow's scale is the shorter side of the page, up to this (the
  /// form's width), so a tablet's glow stays the size of its form.
  final double maxExtent;

  /// The stacked header starts under the top padding; the glow centres a
  /// little into it, whatever the page height.
  static const _stackedHeadCenter =
      ParfaitSpacing.xl +
      ParfaitSpacing.xxxl +
      ParfaitSpacing.xxxl +
      ParfaitSpacing.lg;

  /// The fade in from the top edge: the stacked header's top padding.
  static const _topFade = ParfaitSpacing.xl + ParfaitSpacing.xxxl;

  static const _brandIconAsset = AssetImage('assets/branding/parfait_icon.png');
  static const _blurSigma = 48.0;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final theme = ParfaitTheme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final scale = math.min(size.shortestSide, maxExtent);
        final fromStart = beside ? size.width / 4 : size.width / 2;
        final verticalCenter = beside
            ? size.height / 2
            : centered
            ? size.height * 0.42
            : _stackedHeadCenter;
        final center = Offset(switch (direction) {
          TextDirection.ltr => fromStart,
          TextDirection.rtl => size.width - fromStart,
        }, verticalCenter);
        final icon = scale * 0.9;
        // Quantize icon width into 64dp buckets so resizes reuse the cached
        // one-shot BlurredImage instead of running a live full-screen blur.
        final quantizedIcon = math.max(64.0, ((icon + 63) ~/ 64) * 64.0);
        final surface = theme.colors.surfaces.pageGallery;
        final align = Alignment(
          size.width > 0 ? (center.dx / size.width) * 2 - 1 : 0.0,
          size.height > 0 ? (center.dy / size.height) * 2 - 1 : 0.0,
        );
        return RepaintBoundary(
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: surface,
                  child: Stack(
                    children: [
                      Positioned(
                        left: center.dx - icon / 2,
                        top: center.dy - icon / 2,
                        width: icon,
                        height: icon,
                        child: ColorFiltered(
                          colorFilter: AmbientTone.of(theme),
                          child: Image(
                            image: BlurredImage(
                              _brandIconAsset,
                              sigmaPerWidth: _blurSigma / quantizedIcon,
                            ),
                            filterQuality: FilterQuality.medium,
                            excludeFromSemantics: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: align,
                        radius: 1.05,
                        colors: [
                          surface.withValues(alpha: 0.25),
                          surface.withValues(alpha: 0.52),
                          surface.withValues(alpha: 0.86),
                          surface,
                        ],
                        stops: const [0.0, 0.35, 0.7, 1.0],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: _topFade,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [surface, surface.withValues(alpha: 0.0)],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
