import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';

/// Subtle inset hairline separator with zero Material `Divider` thickness box.
class ParfaitDivider extends StatelessWidget {
  const ParfaitDivider({
    super.key,
    this.color,
    this.thickness = 0.75,
    this.indent = 0,
    this.endIndent = 0,
    this.height,
    this.width,
  }) : axis = Axis.horizontal;

  const ParfaitDivider.vertical({
    super.key,
    this.color,
    this.thickness = 0.75,
    this.indent = 0,
    this.endIndent = 0,
    this.height,
    this.width,
  }) : axis = Axis.vertical;

  final Axis axis;
  final Color? color;
  final double thickness;
  final double indent;
  final double endIndent;
  final double? height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? ParfaitTheme.colorsOf(context).divider;
    if (axis == Axis.vertical) {
      final line = Padding(
        padding: EdgeInsets.only(top: indent, bottom: endIndent),
        child: SizedBox(
          width: thickness,
          height: height ?? double.infinity,
          child: ColoredBox(color: effectiveColor),
        ),
      );
      if (width != null) {
        return SizedBox(
          width: width,
          height: height,
          child: Center(child: line),
        );
      }
      return line;
    }
    final line = Padding(
      padding: EdgeInsetsDirectional.only(start: indent, end: endIndent),
      child: SizedBox(
        height: thickness,
        width: width ?? double.infinity,
        child: ColoredBox(color: effectiveColor),
      ),
    );
    if (height != null) {
      return SizedBox(
        height: height,
        width: width ?? double.infinity,
        child: Center(child: line),
      );
    }
    return line;
  }
}
