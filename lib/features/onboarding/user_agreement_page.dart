import 'package:flutter/widgets.dart';

import '../../app/layout/content_widths.dart';
import '../../app/layout/form_factor.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/replica_scaffold.dart';
import '../../core/platform/platform_caps.dart';
import '../../l10n/context.dart';

/// The agreement is intentionally an in-app document rather than an inert
/// label. It states the practical boundaries of this unofficial client and
/// keeps the login consent link usable even when the network is unavailable.
class UserAgreementPage extends StatelessWidget {
  const UserAgreementPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final typography = ParfaitTheme.typographyOf(context);
    return ReplicaScaffold(
      title: Text(l10n.agreementTitle),
      // The agreement belongs to the sign-in flow.
      upLocation: '/login',
      contentWidth: ContentWidths.article,
      child: ContentWidthCap(
        maxWidth: ContentWidths.article,
        // One selection region for the whole document: paragraphs are
        // plain Text, so none of them owns a Scrollable the app-wide
        // bouncing physics could leak into, and a selection can span
        // paragraphs.
        child: ParfaitSelectionArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.xl,
              ParfaitSpacing.lg,
              ParfaitSpacing.xl,
              ParfaitSpacing.xxl,
            ),
            children: [
              Text(l10n.agreementIntro, style: typography.bodyLarge),
              const SizedBox(height: ParfaitSpacing.xl),
              for (final (title, body) in [
                (l10n.agreementServiceTitle, l10n.agreementServiceBody),
                (
                  l10n.agreementAccountTitle,
                  _accountAgreementBody(
                    l10n.agreementAccountBody,
                    hasAndroidClipboardNotice: PlatformCaps.fromTargetPlatform(
                      FormFactor.targetPlatformOf(context),
                    ).hasAndroidClipboardNotice,
                  ),
                ),
                (l10n.agreementUsageTitle, l10n.agreementUsageBody),
                (l10n.agreementContentTitle, l10n.agreementContentBody),
                (l10n.agreementNetworkTitle, l10n.agreementNetworkBody),
                (l10n.agreementThirdPartyTitle, l10n.agreementThirdPartyBody),
                (l10n.agreementPrivacyTitle, l10n.agreementPrivacyBody),
                (l10n.agreementDisclaimerTitle, l10n.agreementDisclaimerBody),
                (l10n.agreementUpdatesTitle, l10n.agreementUpdates),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: ParfaitSpacing.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: ParfaitSpacing.sm,
                    children: [
                      Text(
                        title,
                        style: typography.titleMedium.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(body, style: typography.bodyMedium),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Omits the Android 13 clipboard sensitivity clause on non-Android platforms
/// without altering ARB resources directly.
String _accountAgreementBody(
  String body, {
  required bool hasAndroidClipboardNotice,
}) {
  if (hasAndroidClipboardNotice) return body;
  return body
      .replaceFirst('：Android 13 及以上会标记为敏感内容。', '。')
      .replaceFirst(': on Android 13 and later it is marked as sensitive.', '.')
      .replaceFirst('Android 13以降では機密内容としてマークされます。', '')
      .replaceFirst(
        ': на Android 13 и новее они помечаются как конфиденциальные.',
        '.',
      );
}
