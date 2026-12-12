import 'package:flutter/widgets.dart';

import '../ui/tokens/parfait_elevation.dart';

/// Temporary shim retaining only constants still referenced by `lib/features/`
/// and `test/` until feature token migration completes.
abstract final class FuncTokens {
  static const Color white = Color(0xFFFFFFFF);
  static const Color transparent = Color(0x00000000);

  static const Color darkBackground = Color(0xFF121212);
  static const Color darkText = Color(0xFFEDEDED);
  static const Color lightBackground = Color(0xFFFAFAFA);
  static const Color lightText = Color(0xFF1C1C1E);

  static const Color imageOverlay = Color(0x3DFFFFFF);
  static const Color imageControl = Color(0x8C000000);
  static const Color onImageControl = white;

  static const List<BoxShadow> lightLayerLift = ParfaitElevation.lightLayerLift;
  static const List<BoxShadow> darkLayerLift = ParfaitElevation.darkLayerLift;

  static const Color networkProbeDnsWarning = Color(0xFFEF6C00);
  static const Color networkProbeSuccess = Color(0xFF388E3C);
  static const Color networkProbeWarning = Color(0xFFF57C00);
  static const Color networkProbeError = Color(0xFFD32F2F);
  static const Color networkProbeEch = Color(0xFF00796B);
  static const Color networkProbeNoSni = Color(0xFF303F9F);
  static const Color networkProbeNeutral = Color(0xFF616161);
}
