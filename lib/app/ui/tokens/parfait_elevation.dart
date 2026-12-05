import 'package:flutter/widgets.dart';

/// Calibrated analytical `RRect` ambient shadow presets.
///
/// Feed cards and dark/OLED `Level 1` groups stay strictly shadow-free (`none`);
/// light `Level 1` groups take at most one soft shadow; static `Level 3`
/// overlays (dialogs, floating bars, menus) may use a two-stop ambient lift.
abstract final class ParfaitElevation {
  static const List<BoxShadow> none = <BoxShadow>[];

  static const List<BoxShadow> groupLight = <BoxShadow>[
    BoxShadow(color: Color(0x0A000000), blurRadius: 12, offset: Offset(0, 2)),
  ];

  static const List<BoxShadow> scrollEdgeDark = <BoxShadow>[
    BoxShadow(color: Color(0x29000000), blurRadius: 12, offset: Offset(0, 2)),
  ];

  static const List<BoxShadow> floatingLight = <BoxShadow>[
    BoxShadow(color: Color(0x14000000), blurRadius: 24, offset: Offset(0, 8)),
    BoxShadow(color: Color(0x08000000), blurRadius: 6, offset: Offset(0, 2)),
  ];

  static const List<BoxShadow> floatingDark = <BoxShadow>[
    BoxShadow(color: Color(0x3D000000), blurRadius: 24, offset: Offset(0, 8)),
  ];

  static List<BoxShadow> dialogFor(Brightness brightness) =>
      brightness == Brightness.dark ? floatingDark : floatingLight;
}
