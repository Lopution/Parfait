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

  static const List<BoxShadow> lightBarShadow = <BoxShadow>[
    BoxShadow(color: Color(0x1A000000), offset: Offset(0, -1), blurRadius: 2),
    BoxShadow(color: Color(0x0A000000), offset: Offset(0, -1), blurRadius: 5),
  ];

  static const List<BoxShadow> darkBarShadow = <BoxShadow>[
    BoxShadow(color: Color(0x47000000), offset: Offset(0, -1), blurRadius: 2),
    BoxShadow(color: Color(0x29000000), offset: Offset(0, -1), blurRadius: 5),
  ];

  static const List<BoxShadow> lightLayerLift = <BoxShadow>[
    BoxShadow(color: Color(0x14000000), offset: Offset(0, 1), blurRadius: 3),
    BoxShadow(color: Color(0x1F000000), offset: Offset(0, 6), blurRadius: 20),
  ];

  static const List<BoxShadow> darkLayerLift = <BoxShadow>[
    BoxShadow(color: Color(0x66000000), offset: Offset(0, 1), blurRadius: 3),
    BoxShadow(color: Color(0x8C000000), offset: Offset(0, 8), blurRadius: 24),
  ];

  static List<BoxShadow> dialogFor(Brightness brightness) =>
      brightness == Brightness.dark ? floatingDark : floatingLight;
}
