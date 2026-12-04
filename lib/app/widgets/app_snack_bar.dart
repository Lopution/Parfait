import 'package:flutter/widgets.dart';

import 'prompt_host.dart';

export 'prompt_host.dart' show PromptAction, PromptKind, defaultPromptDuration;

/// Single entry for in-app transient feedback (C5d).
///
/// Callers pass a localized message; duration escapes only when a call site
/// genuinely needs longer dwell time. The prompt goes to the app's one
/// [PromptHost], which places it above the bottom chrome on screen and
/// keeps it across navigation — position, motion and dwell are never the
/// caller's business.
VoidCallback showAppSnackBar(
  BuildContext context,
  String message, {
  Duration duration = defaultPromptDuration,
  PromptAction? action,
  bool replaceCurrent = true,
  PromptKind kind = PromptKind.info,
  bool stack = false,
}) {
  return PromptHost.of(context).show(
    message,
    duration: duration,
    action: action,
    replaceCurrent: replaceCurrent,
    kind: kind,
    stack: stack,
  );
}

/// [showAppSnackBar] for feedback that lands after an await: the host is
/// taken now, so the returned callback still shows [message] once the
/// context that asked is gone.
VoidCallback deferAppSnackBar(
  BuildContext context,
  String message, {
  PromptKind kind = PromptKind.info,
}) {
  final present = deferAppSnackBarPresenter(context);
  return () => present(message, kind: kind);
}

/// Captures the active [PromptHost] before an `await` so callers that compute
/// their final message or action asynchronously still deliver feedback if the
/// originating page has already popped (FB-04, FB-15).
void Function(
  String message, {
  Duration duration,
  PromptAction? action,
  bool replaceCurrent,
  PromptKind kind,
  bool stack,
})
deferAppSnackBarPresenter(BuildContext context) {
  final host = PromptHost.of(context);
  return (
    String message, {
    Duration duration = defaultPromptDuration,
    PromptAction? action,
    bool replaceCurrent = true,
    PromptKind kind = PromptKind.info,
    bool stack = false,
  }) {
    if (!host.mounted) return;
    host.show(
      message,
      duration: duration,
      action: action,
      replaceCurrent: replaceCurrent,
      kind: kind,
      stack: stack,
    );
  };
}
