import 'package:flutter/widgets.dart';
import '../../../app/ui/chrome/parfait_scaffold.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../core/bookmark/bookmark_models.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../settings_catalog.dart';
import '../../../app/layout/content_widths.dart';

class BrowseSettingsPage extends ConsumerWidget {
  const BrowseSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(settingsProvider);
    final settings = state.value;
    if (settings == null) {
      return settingsUnavailable(
        context,
        ref,
        state,
        titleKey: 'browseSettings',
      );
    }
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(context.l10n.browseSettings),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
          ),
          children: [
            SettingsGroup(
              children: [
                SettingsControl(
                  setting: Setting.blockR18,
                  value: settings.enableLocalBlockR18,
                  onChanged: (value) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setLocalBlockR18(value),
                  ),
                ),
                SettingsControl(
                  setting: Setting.blockAI,
                  value: settings.enableLocalBlockAI,
                  onChanged: (value) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setLocalBlockAI(value),
                  ),
                ),
                SettingsControl(
                  setting: Setting.hideMuted,
                  subtitle: Text(context.l10n.hideMutedHint),
                  value: settings.hideMuted,
                  onChanged: (value) => persistSettings(
                    context,
                    () =>
                        ref.read(settingsProvider.notifier).setHideMuted(value),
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
                  onChanged: (density) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setFeedDensity(density),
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
                    onChanged: (mode) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setDesktopDetailMode(mode),
                    ),
                  ),
                SettingsMenuTile<PreviewQuality>(
                  setting: Setting.previewQuality,
                  value: settings.previewQuality,
                  options: _qualityOptions(context, PreviewQuality.values),
                  onChanged: (quality) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setPreviewQuality(quality),
                  ),
                ),
                SettingsMenuTile<DetailQuality>(
                  setting: Setting.detailQuality,
                  value: settings.detailQuality,
                  options: _qualityOptions(context, const [
                    DetailQuality.large,
                    DetailQuality.original,
                  ]),
                  onChanged: (quality) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setDetailQuality(quality),
                  ),
                ),
                SettingsMenuTile<ViewQuality>(
                  setting: Setting.viewQuality,
                  value: settings.viewQuality,
                  options: _qualityOptions(context, const [
                    ViewQuality.large,
                    ViewQuality.original,
                  ]),
                  onChanged: (quality) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setViewQuality(quality),
                  ),
                ),
                SettingsMenuTile<DetailQuality>(
                  setting: Setting.novelImageQuality,
                  value: settings.novelImageQuality,
                  options: _qualityOptions(context, const [
                    DetailQuality.large,
                    DetailQuality.original,
                  ]),
                  onChanged: (quality) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setNovelImageQuality(quality),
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
                  onChanged: (restrict) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setDefaultBookmarkRestrict(restrict),
                  ),
                ),
                SettingsControl(
                  setting: Setting.bookmarkAttachWorkTags,
                  subtitle: Text(context.l10n.bookmarkAttachWorkTagsHint),
                  value: settings.bookmarkAttachWorkTags,
                  onChanged: (value) => persistSettings(
                    context,
                    () => ref
                        .read(settingsProvider.notifier)
                        .setBookmarkAttachWorkTags(value),
                  ),
                ),
              ],
            ),
            SettingsGroup(
              children: [
                SettingsTile(
                  setting: SettingsPageRef.recommendation,
                  onTap: () => openSettingsPage(
                    context,
                    SettingsPageRef.recommendation.path,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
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

String _qualityText(BuildContext context, Object quality) {
  return switch (quality) {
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
}
