import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

class LanguageSettingsPage extends ConsumerWidget {
  const LanguageSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'languageSettings',
    childrenBuilder: (context, ref, settings) => [
      SettingsGroup(
        setting: Setting.appLanguage,
        children: [
          for (final item in languageItems)
            SettingsChoiceTile(
              selected: settings.languageTag == item.$2,
              title: Text(item.$1),
              onTap: persistSettingTap(
                context,
                ref,
                (s) => s.copyWith(languageTag: item.$2),
              ),
            ),
        ],
      ),
    ],
  );
}
