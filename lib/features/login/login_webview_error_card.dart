import 'package:flutter/widgets.dart';

import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../l10n/context.dart';

/// Shared bottom-left error card for the authorization WebViews
/// (`login_webview_page.dart` on mobile, `login_webview_desktop_page.dart`
/// on Windows). Both pages render the identical surface — this widget owns
/// the structure so the two can no longer drift:
///
/// `Align(bottomLeft)` → `SafeArea` → `Padding(16)` →
/// `ParfaitSurface(dangerSoft)` with the message and a consistent action row.
///
/// The action set encodes the shared contract:
///
/// - recoverable error → `onReload` ("重新加载") + `onDismiss` ("知道了");
/// - fatal error in login mode → `onRestart` ("重新登录") — the PKCE
///   session is dead and must be rebuilt in place;
/// - fatal error in signup mode → `onReload` only — there is no session
///   to restart, so reloading the document is the only recovery.
///
/// What each callback does is the caller's contract; this card only
/// decides which actions exist for a given error state.
///
/// [describeWebViewFailure] is the matching message-shape contract: both
/// pages report `'<type> <host>'` so the card's details show what failed
/// and on which host, without echoing the full URL or its query string.
String describeWebViewFailure(Object type, Uri? uri) {
  final host = uri?.host ?? '';
  return host.isEmpty ? '$type' : '$type $host';
}

class LoginWebViewErrorCard extends StatelessWidget {
  const LoginWebViewErrorCard({
    super.key,
    required this.message,
    required this.fatal,
    required this.signup,
    required this.onReload,
    required this.onRestart,
    required this.onDismiss,
    this.onOpenInBrowser,
    this.onPasteCallback,
    this.error,
  });

  /// Localized error description already resolved by the caller.
  final String message;

  /// Raw diagnostic (an exchange exception, an invalid callback reason, a
  /// `'<type> <host>'` failure), recorded in the crash log and copied by
  /// the card's diagnostics button, never shown; `null` when there is
  /// none.
  final Object? error;

  /// Whether the error killed the PKCE session. Recoverable errors keep the
  /// session alive, so the same page can continue after a reload.
  final bool fatal;

  /// Signup (`create=true`) mode has no PKCE session — its fatal card can
  /// only reload the document, never restart a session.
  final bool signup;

  /// Reloads the current document in place (recoverable retry, and the
  /// fatal action in signup mode).
  final VoidCallback onReload;

  /// Rebuilds the OAuth session in place (fatal action in login mode).
  final VoidCallback onRestart;

  /// Clears a recoverable error without reloading.
  final VoidCallback onDismiss;

  /// Optional external browser fallback shown alongside reload on recoverable
  /// WebView errors.
  final VoidCallback? onOpenInBrowser;

  /// Optional manual callback / token paste fallback shown on recoverable
  /// login WebView errors.
  final VoidCallback? onPasteCallback;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final typography = ParfaitTheme.typographyOf(context);
    return Align(
      alignment: AlignmentDirectional.bottomStart,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(FuncSpacing.lg),
          child: ParfaitSurface(
            color: colors.dangerSoft,
            borderRadius: ParfaitShape.card,
            padding: const EdgeInsets.all(FuncSpacing.md),
            child: DefaultTextStyle.merge(
              style: typography.bodyMedium.copyWith(color: colors.danger),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(message),
                  if (error != null) ...[
                    FailureReport(action: message, error: error!),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: CopyDiagnosticsButton(error: error!),
                    ),
                  ],
                  const SizedBox(height: FuncSpacing.xs),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: FuncSpacing.xs,
                    runSpacing: FuncSpacing.xs,
                    children: [
                      if (fatal)
                        signup
                            ? ParfaitButton.quiet(
                                foregroundColor: colors.danger,
                                onPressed: onReload,
                                child: Text(context.l10n.loginReload),
                              )
                            : ParfaitButton.quiet(
                                foregroundColor: colors.danger,
                                onPressed: onRestart,
                                child: Text(context.l10n.loginRestart),
                              )
                      else ...[
                        if (onOpenInBrowser != null)
                          ParfaitButton.quiet(
                            foregroundColor: colors.danger,
                            onPressed: onOpenInBrowser,
                            child: Text(context.l10n.openInBrowser),
                          ),
                        if (onPasteCallback != null)
                          ParfaitButton.quiet(
                            foregroundColor: colors.danger,
                            onPressed: onPasteCallback,
                            child: Text(context.l10n.loginPasteCallback),
                          ),
                        ParfaitButton.quiet(
                          foregroundColor: colors.danger,
                          onPressed: onReload,
                          child: Text(context.l10n.loginReload),
                        ),
                        ParfaitButton.quiet(
                          foregroundColor: colors.danger,
                          onPressed: onDismiss,
                          child: Text(context.l10n.dismiss),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
