import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';

/// Isolated [InheritedWidget] for [GlassMaterialMode] so toggling floating
/// chrome glass never notifies feed cards, text rows, or typography consumers.
class GlassScope extends InheritedWidget {
  const GlassScope({super.key, required this.mode, required super.child});

  final GlassMaterialMode mode;

  static GlassMaterialMode of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>()?.mode ??
      GlassMaterialMode.none;

  @override
  bool updateShouldNotify(GlassScope oldWidget) => oldWidget.mode != mode;
}
