import 'package:flutter/widgets.dart';

import '../primitives/parfait_surface.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Native Parfait continuous-superellipse modal dialog shell.
class ParfaitDialog extends StatelessWidget {
  const ParfaitDialog({
    super.key,
    required this.backgroundColor,
    required this.brightness,
    required this.titleStyle,
    required this.bodyStyle,
    this.borderSide = BorderSide.none,
    this.title,
    this.content,
    this.actions,
    this.scrollable = false,
    this.contentWrapper,
  });

  final Color backgroundColor;
  final Brightness brightness;
  final TextStyle titleStyle;
  final TextStyle bodyStyle;
  final BorderSide borderSide;
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final bool scrollable;

  /// Optional wrapper around the inner body (used during M1a transition to
  /// provide an inner transparent `Material` for legacy dialog children).
  final Widget Function(BuildContext context, Widget child)? contentWrapper;

  @override
  Widget build(BuildContext context) {
    final hasActions = actions != null && actions!.isNotEmpty;
    final styledTitle = title == null
        ? null
        : DefaultTextStyle.merge(style: titleStyle, child: title!);
    final styledContent = content == null
        ? null
        : DefaultTextStyle.merge(style: bodyStyle, child: content!);

    Widget bodyColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (scrollable)
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?styledTitle,
                  if (styledTitle != null && styledContent != null)
                    const SizedBox(height: ParfaitSpacing.sm),
                  ?styledContent,
                ],
              ),
            ),
          )
        else ...[
          ?styledTitle,
          if (styledTitle != null && styledContent != null)
            const SizedBox(height: ParfaitSpacing.sm),
          if (styledContent != null)
            Flexible(child: SingleChildScrollView(child: styledContent)),
        ],
        if (hasActions) ...[
          const SizedBox(height: ParfaitSpacing.lg),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: ParfaitSpacing.sm,
            overflowSpacing: ParfaitSpacing.sm,
            children: actions!,
          ),
        ],
      ],
    );

    bodyColumn = Padding(
      padding: ParfaitSpacing.dialogPadding,
      child: bodyColumn,
    );
    if (contentWrapper != null) {
      bodyColumn = contentWrapper!(context, bodyColumn);
    }

    return Center(
      child: Padding(
        padding: ParfaitSpacing.allLg,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 460),
          child: ParfaitSurface(
            color: backgroundColor,
            borderRadius: ParfaitShape.dialog,
            borderSide: borderSide,
            shadows: ParfaitElevation.dialogFor(brightness),
            clipContent: true,
            child: bodyColumn,
          ),
        ),
      ),
    );
  }
}
