import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../icons/app_icons.dart';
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

class _MutedCoverHostState extends State<MutedCoverHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _veilOpacity = AnimationController(
    vsync: this,
    value: 0,
  );
  late final Animation<double> _curvedOpacity = _veilOpacity.drive(
    CurveTween(curve: MotionTokens.stateFadeCurve),
  );
  String? _fadingLabel;

  @override
  void initState() {
    super.initState();
    _veilOpacity.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _fadingLabel != null) {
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
        _veilOpacity.value = 0;
        _fadingLabel = null;
      } else {
        _fadingLabel = oldLabel;
        _veilOpacity.value = 1;
        unawaited(_veilOpacity.animateBack(0, duration: duration));
      }
    } else if (newLabel != null && _fadingLabel != null) {
      _veilOpacity.stop();
      _veilOpacity.value = 0;
      _fadingLabel = null;
    }
  }

  @override
  void dispose() {
    _veilOpacity.removeStatusListener(_onStatus);
    _veilOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mutedLabel = widget.mutedLabel;
    if (mutedLabel != null) {
      return MutedCover(reasonLabel: mutedLabel, child: widget.image);
    }
    final fadingLabel = _fadingLabel;
    if (fadingLabel == null) return widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: FadeTransition(
                opacity: _curvedOpacity,
                alwaysIncludeSemantics: true,
                child: _MutedVeil(reasonLabel: fadingLabel),
              ),
            ),
          ),
        ),
      ],
    );
  }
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
