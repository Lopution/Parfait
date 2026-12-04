import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/ui/overlays/parfait_banner.dart';
import 'package:parfait/app/widgets/prompt_host.dart';
import 'package:parfait/core/platform/accessibility.dart';

/// `MaterialApp.builder` that installs the prompt host the way app.dart
/// does. The platform timeout channel is the external boundary: the no-op
/// driver keeps every prompt at its base duration.
Widget promptHostBuilder(BuildContext context, Widget? child) =>
    PromptHost(accessibility: const NoopAppAccessibility(), child: child!);

/// The prompt on screen.
Finder get shownPrompt => find.byKey(PromptHost.promptKey);

/// The prompt's action button.
Finder promptAction(String label) => find.descendant(
  of: find.byKey(ParfaitBannerCard.actionKey),
  matching: find.text(label),
);

/// The card of the prompt showing [message].
Finder promptCard(String message) => find
    .ancestor(of: find.text(message), matching: find.byType(ParfaitBannerCard))
    .first;
