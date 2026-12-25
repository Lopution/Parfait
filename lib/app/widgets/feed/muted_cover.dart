import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../icons/app_icons.dart';
import '../../motion/hero_chrome.dart' show DirectFadeTransition;
import '../../motion/motion_tokens.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';

/// Session-local set of muted works the user has revealed by tapping the
/// blurred card. Revealing is presentation-only: it never touches the
/// MuteStore, and the set resets with the app session.
class RevealedMuteIds extends Notifier<Set<int>> {
  @override
  Set<int> build() => const {};

  void reveal(int id) => state = {...state, id};
}

final revealedMuteIdsProvider = NotifierProvider<RevealedMuteIds, Set<int>>(
  RevealedMuteIds.new,
);

/// [revealedMuteIdsProvider] for novel rows: a novel may share an
/// illust's id.
final revealedMutedNovelIdsProvider =
    NotifierProvider<RevealedMuteIds, Set<int>>(RevealedMuteIds.new);

/// The blur+reveal card variant for a muted object: the artwork, blurred
/// once at decode, under a labelled cover; tapping reveals it in place.
/// Rendered instead of the normal preview when `muteHitFor` reports a hit
/// and the user keeps the default blur display mode.
class MutedCover extends StatelessWidget {
  const MutedCover({super.key, required this.child, required this.reasonLabel});

  /// How strongly a muted work's image is blurred ([PixivImage.blur]), in
  /// logical pixels.
  static const blurSigma = 10.0;

  /// The card's image, blurred by [blurSigma] and clipped to the card.
  final Widget child;

  /// Why the work is muted (tag name / author name / work title).
  final String reasonLabel;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned.fill(child: _MutedVeil(reasonLabel: reasonLabel)),
      ],
    );
  }
}

/// Hosts either [MutedCover] (while [mutedLabel] is non-null) or [child].
/// When [mutedLabel] clears in place, [MutedCover] unmounts immediately while
/// a non-interactive veil fades out over [MotionTokens.stateFade], revealing
/// the artwork smoothly without flashing on remounts of already-revealed cards.
class MutedCoverHost extends StatefulWidget {
  const MutedCoverHost({
    super.key,
    required this.mutedLabel,
    required this.image,
    required this.child,
  });

  final String? mutedLabel;
  final Widget image;
  final Widget child;

  @override
  State<MutedCoverHost> createState() => _MutedCoverHostState();
}

class _MutedCoverHostState extends State<MutedCoverHost> {
  String? _fadingLabel;
  Duration _fadingDuration = Duration.zero;

  void _onFadeFinished() {
    if (mounted && _fadingLabel != null) {
      setState(() => _fadingLabel = null);
    }
  }

  @override
  void didUpdateWidget(MutedCoverHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldLabel = oldWidget.mutedLabel;
    final newLabel = widget.mutedLabel;
    if (oldLabel != null && newLabel == null) {
      final duration = MotionTokens.resolve(context, MotionTokens.stateFade);
      if (duration == Duration.zero) {
        _fadingLabel = null;
      } else {
        _fadingLabel = oldLabel;
        _fadingDuration = duration;
      }
    } else if (newLabel != null && _fadingLabel != null) {
      _fadingLabel = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final mutedLabel = widget.mutedLabel;
    if (mutedLabel != null) {
      return MutedCover(reasonLabel: mutedLabel, child: widget.image);
    }
    final fadingLabel = _fadingLabel;
    // Keep [widget.child] in slot 0 across fading -> settled so PixivImage /
    // Hero never unmounts and remounts when the veil completes.
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (fadingLabel != null)
          Positioned.fill(
            child: IgnorePointer(
              child: _FadingMutedVeil(
                reasonLabel: fadingLabel,
                duration: _fadingDuration,
                onFinished: _onFadeFinished,
              ),
            ),
          ),
      ],
    );
  }
}

/// Ticker-owning leaf mounted only for the brief reveal fade after unmuting,
/// keeping non-muted cards free of AnimationControllers (`MOTION-06`).
class _FadingMutedVeil extends StatefulWidget {
  const _FadingMutedVeil({
    required this.reasonLabel,
    required this.duration,
    required this.onFinished,
  });

  final String reasonLabel;
  final Duration duration;
  final VoidCallback onFinished;

  @override
  State<_FadingMutedVeil> createState() => _FadingMutedVeilState();
}

class _FadingMutedVeilState extends State<_FadingMutedVeil>
    with SingleTickerProviderStateMixin {
  late final AnimationController _opacity = AnimationController(
    vsync: this,
    value: 1.0,
  );
  late final Animation<double> _curvedOpacity = _opacity.drive(
    CurveTween(curve: MotionTokens.stateFadeCurve),
  );

  @override
  void initState() {
    super.initState();
    _opacity.addStatusListener(_onStatus);
    unawaited(_opacity.animateBack(0.0, duration: widget.duration));
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      widget.onFinished();
    }
  }

  @override
  void dispose() {
    _opacity.removeStatusListener(_onStatus);
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DirectFadeTransition(
    opacity: _curvedOpacity,
    alwaysIncludeSemantics: true,
    child: ExcludeSemantics(child: _MutedVeil(reasonLabel: widget.reasonLabel)),
  );
}

class _MutedVeil extends StatelessWidget {
  const _MutedVeil({required this.reasonLabel});

  final String reasonLabel;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: ParfaitShape.artwork,
        color: colors.surfaces.inset.withValues(alpha: 0.55),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.eyeOff, color: colors.textSecondary, size: 30),
            const SizedBox(height: ParfaitSpacing.xs),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
              ),
              child: Text(
                reasonLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ParfaitTheme.typographyOf(context).bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
