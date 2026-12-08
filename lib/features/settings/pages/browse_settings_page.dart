import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../core/bookmark/bookmark_models.dart';
import '../../../core/settings/app_settings.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

class BrowseSettingsPage extends ConsumerWidget {
  const BrowseSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'browseSettings',
    childrenBuilder: (context, ref, settings) => [
      SettingsGroup(
        children: [
          SettingsControl(
            setting: Setting.blockR18,
            value: settings.enableLocalBlockR18,
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setLocalBlockR18(v),
            ),
          ),
          SettingsControl(
            setting: Setting.blockAI,
            value: settings.enableLocalBlockAI,
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setLocalBlockAI(v),
            ),
          ),
          SettingsControl(
            setting: Setting.hideMuted,
            subtitle: Text(context.l10n.hideMutedHint),
            value: settings.hideMuted,
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setHideMuted(v),
            ),
          ),
        ],
      ),
      SettingsGroup(
        children: [
          SettingsMenuTile<FeedDensity>(
            setting: Setting.feedDensity,
            value: settings.feedDensity,
            options: [
              for (final density in FeedDensity.values)
                AppMenuEntry(
                  value: density,
                  label: _densityText(context, density),
                ),
            ],
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setFeedDensity(v),
            ),
          ),
          if (Setting.desktopDetailMode.available)
            SettingsMenuTile<DesktopDetailMode>(
              setting: Setting.desktopDetailMode,
              value: settings.desktopDetailMode,
              options: [
                for (final mode in DesktopDetailMode.values)
                  AppMenuEntry(
                    value: mode,
                    label: _desktopDetailModeText(context, mode),
                  ),
              ],
              onChanged: persistSetting(
                context,
                ref,
                (n, v) => n.setDesktopDetailMode(v),
              ),
            ),
          SettingsMenuTile<PreviewQuality>(
            setting: Setting.previewQuality,
            value: settings.previewQuality,
            options: _qualityOptions(context, PreviewQuality.values),
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setPreviewQuality(v),
            ),
          ),
          SettingsMenuTile<DetailQuality>(
            setting: Setting.detailQuality,
            value: settings.detailQuality,
            options: _qualityOptions(context, const [
              DetailQuality.large,
              DetailQuality.original,
            ]),
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setDetailQuality(v),
            ),
          ),
          SettingsMenuTile<ViewQuality>(
            setting: Setting.viewQuality,
            value: settings.viewQuality,
            options: _qualityOptions(context, const [
              ViewQuality.large,
              ViewQuality.original,
            ]),
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setViewQuality(v),
            ),
          ),
          SettingsMenuTile<DetailQuality>(
            setting: Setting.novelImageQuality,
            value: settings.novelImageQuality,
            options: _qualityOptions(context, const [
              DetailQuality.large,
              DetailQuality.original,
            ]),
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setNovelImageQuality(v),
            ),
          ),
        ],
      ),
      SettingsGroup(
        children: [
          SettingsMenuTile<BookmarkRestrict>(
            setting: Setting.defaultBookmarkRestrict,
            value: settings.defaultBookmarkRestrict,
            options: [
              AppMenuEntry(
                value: BookmarkRestrict.public,
                label: context.l10n.restrictPublic,
              ),
              AppMenuEntry(
                value: BookmarkRestrict.private,
                label: context.l10n.restrictPrivate,
              ),
            ],
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setDefaultBookmarkRestrict(v),
            ),
          ),
          SettingsControl(
            setting: Setting.bookmarkAttachWorkTags,
            subtitle: Text(context.l10n.bookmarkAttachWorkTagsHint),
            value: settings.bookmarkAttachWorkTags,
            onChanged: persistSetting(
              context,
              ref,
              (n, v) => n.setBookmarkAttachWorkTags(v),
            ),
          ),
        ],
      ),
      SettingsGroup(
        children: [
          SettingsTile(
            setting: SettingsPageRef.recommendation,
            onTap: () =>
                openSettingsPage(context, SettingsPageRef.recommendation.path),
          ),
        ],
      ),
    ],
  );
}

String _densityText(BuildContext context, FeedDensity density) =>
    switch (density) {
      FeedDensity.compact => context.l10n.feedDensityCompact,
      FeedDensity.standard => context.l10n.feedDensityStandard,
      FeedDensity.comfortable => context.l10n.feedDensityComfortable,
    };

String _desktopDetailModeText(BuildContext context, DesktopDetailMode mode) =>
    switch (mode) {
      DesktopDetailMode.modal => context.l10n.desktopDetailModeModal,
      DesktopDetailMode.inspector => context.l10n.desktopDetailModeInspector,
    };

List<AppMenuEntry<T>> _qualityOptions<T extends Object>(
  BuildContext context,
  List<T> qualities,
) => [
  for (final quality in qualities)
    AppMenuEntry<T>(value: quality, label: _qualityText(context, quality)),
];

String _qualityText(BuildContext context, Object quality) => switch (quality) {
  PreviewQuality.medium ||
  ViewQuality.medium ||
  DetailQuality.medium => context.l10n.qualityMedium,
  PreviewQuality.large ||
  ViewQuality.large ||
  DetailQuality.large => context.l10n.qualityLarge,
  ViewQuality.original ||
  DetailQuality.original => context.l10n.qualityOriginal,
  _ => context.l10n.qualityLarge,
};
