import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';

/// Isolated [InheritedTheme] for [GlassMaterialMode] so toggling floating
/// chrome glass never notifies feed cards, text rows, or typography consumers.
class GlassScope extends InheritedTheme {
  const GlassScope({super.key, required this.mode, required super.child});

  final GlassMaterialMode mode;

  static GlassMaterialMode? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>()?.mode;

  static GlassMaterialMode of(BuildContext context) =>
      maybeOf(context) ?? GlassMaterialMode.none;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      GlassScope(mode: mode, child: child);

  @override
  bool updateShouldNotify(GlassScope oldWidget) => oldWidget.mode != mode;
}
