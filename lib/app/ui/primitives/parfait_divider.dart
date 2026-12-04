import 'package:flutter/widgets.dart';

/// Subtle inset hairline separator with zero Material `Divider` thickness box.
class ParfaitDivider extends StatelessWidget {
  const ParfaitDivider({
    super.key,
    required this.color,
    this.thickness = 0.75,
    this.indent = 0,
    this.endIndent = 0,
  });

  final Color color;
  final double thickness;
  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsetsDirectional.only(start: indent, end: endIndent),
      child: SizedBox(
        height: thickness,
        width: double.infinity,
        child: ColoredBox(color: color),
      ),
    );
  }
}
