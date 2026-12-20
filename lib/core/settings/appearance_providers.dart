import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_settings.dart';
import 'settings_controller.dart';

/// Fine-grained appearance providers isolated from [settings_controller.dart]
/// so toggling glass mode or tab transitions never rebuilds unrelated subtrees.
final glassMaterialModeProvider = Provider<GlassMaterialMode>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.appearance.glassMode ?? GlassMaterialMode.none,
    ),
  );
});

final tabTransitionStyleProvider = Provider<TabTransitionStyle>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) =>
          async.value?.appearance.tabTransition ?? TabTransitionStyle.slide,
    ),
  );
});

final autoHideFloatingChromeProvider = Provider<bool>((ref) {
  return ref.watch(
    settingsProvider.select(
      (async) => async.value?.autoHideFloatingChrome ?? true,
    ),
  );
});
