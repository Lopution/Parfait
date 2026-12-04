import 'package:flutter/widgets.dart';

import '../../app/layout/content_widths.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/replica_scaffold.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';

/// The agreement is intentionally an in-app document rather than an inert
/// label. It states the practical boundaries of this unofficial client and
/// keeps the login consent link usable even when the network is unavailable.
class UserAgreementPage extends StatelessWidget {
  const UserAgreementPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ReplicaScaffold(
      title: Text(l10n.agreementTitle),
      // The agreement belongs to the sign-in flow.
      upLocation: '/login',
      contentWidth: ContentWidths.article,
      child: Align(
        alignment: Alignment.topCenter,
        // Article-role width cap — a readable line length on wide
        // surfaces. This is a content-width role, not a breakpoint.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: ContentWidths.article),
          // One selection region for the whole document: paragraphs are
          // plain Text, so none of them owns a Scrollable the app-wide
          // bouncing physics could leak into, and a selection can span
          // paragraphs.
          child: ParfaitSelectionArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                FuncSpacing.xl,
                FuncSpacing.lg,
                FuncSpacing.xl,
                FuncSpacing.xxl,
              ),
              children: [
                Text(
                  l10n.agreementIntro,
                  style: ParfaitTheme.of(context).typography.bodyLarge,
                ),
                const SizedBox(height: FuncSpacing.xl),
                for (final (title, body) in [
                  (l10n.agreementServiceTitle, l10n.agreementServiceBody),
                  (
                    l10n.agreementAccountTitle,
                    _accountAgreementBody(
                      l10n.agreementAccountBody,
                      ParfaitTheme.of(context).platform,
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
                  _AgreementSection(title: title, body: body),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AgreementSection extends StatelessWidget {
  const _AgreementSection({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.of(context).typography;
    return Padding(
      padding: const EdgeInsets.only(bottom: FuncSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: typography.titleMedium.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: FuncSpacing.sm),
          Text(body, style: typography.bodyMedium),
        ],
      ),
    );
  }
}

/// Omits the Android 13 clipboard sensitivity clause on non-Android platforms
/// without altering ARB resources directly.
String _accountAgreementBody(String body, TargetPlatform platform) {
  if (platform == TargetPlatform.android) return body;
  return body
      .replaceFirst('：Android 13 及以上会标记为敏感内容。', '。')
      .replaceFirst(': on Android 13 and later it is marked as sensitive.', '.')
      .replaceFirst('Android 13以降では機密内容としてマークされます。', '')
      .replaceFirst(
        ': на Android 13 и новее они помечаются как конфиденциальные.',
        '.',
      );
}
