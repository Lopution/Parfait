import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/clipboard.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/display_actions.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../core/download/download_destination.dart';
import '../../../core/platform/saf_tree.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../saf_tree_name.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

/// Single-entry save location chooser (D5): album vs SAF folder. Album
/// defaults to the built-in Parfait album with an optional custom name;
/// folder mode only accepts the system SAF tree URI.
class DownloadDestinationPage extends ConsumerStatefulWidget {
  const DownloadDestinationPage({super.key});

  @override
  ConsumerState<DownloadDestinationPage> createState() =>
      _DownloadDestinationPageState();
}

class _DownloadDestinationPageState
    extends ConsumerState<DownloadDestinationPage> {
  late final TextEditingController _albumController;

  /// The custom album name is a draft (explicit 保存 commit), so an
  /// uncommitted edit counts as dirty for the leave guard — same contract
  /// as the browse custom source and download naming template fields.
  bool _albumDirty = false;

  @override
  void initState() {
    super.initState();
    _albumController = TextEditingController();
  }

  @override
  void dispose() {
    _albumController.dispose();
    super.dispose();
  }

  Future<void> _saveAlbum() async {
    final trimmed = _albumController.text.trim();
    final DownloadDestination next;
    final String? committedName;
    if (trimmed.isEmpty) {
      next = DownloadDestination.builtin;
      committedName = null;
    } else {
      final name = DownloadDestination.normalizeAlbumName(trimmed);
      if (name == null) {
        showAppSnackBar(context, context.l10n.saveLocationAlbumInvalid);
        return;
      }
      next = DownloadDestination.customAlbum(name);
      committedName = name;
    }
    final saved = await _saveDestination(next);
    if (saved && mounted) {
      // Committed: the draft became the persisted value, so leaving no
      // longer needs the discard prompt — unless it was edited during the
      // write, when it is a newer draft.
      final currentTrimmed = _albumController.text.trim();
      setState(
        () => _albumDirty = committedName == null
            ? currentTrimmed.isNotEmpty
            : DownloadDestination.normalizeAlbumName(currentTrimmed) !=
                  committedName,
      );
      showAppSnackBar(context, context.l10n.saved);
    }
  }

  Future<void> _resetDestination() async {
    final saved = await _saveDestination(DownloadDestination.builtin);
    if (saved && mounted) {
      _albumController.clear();
      setState(() => _albumDirty = false);
      showAppSnackBar(context, context.l10n.saved);
    }
  }

  Future<void> _selectBuiltin() async {
    final saved = await _saveDestination(DownloadDestination.builtin);
    if (saved && mounted && _albumDirty) {
      setState(() => _albumDirty = _albumController.text.trim().isNotEmpty);
    }
  }

  Future<bool> _saveDestination(DownloadDestination next) => persistSettings(
    context,
    () => ref
        .read(settingsProvider.notifier)
        .patch((s) => s.copyWith(downloadDestination: next)),
  );

  @override
  Widget build(BuildContext context) => SettingsLoadedPage(
    titleKey: 'saveLocation',
    dirty: _albumDirty,
    childrenBuilder: (context, ref, settings) {
      final destination = settings.downloadDestination;
      // A dirty field is the user's uncommitted draft: never sync the
      // persisted value over it. A clean field tracks the stored name.
      if (!_albumDirty &&
          _albumController.text != (destination.customAlbumName ?? '')) {
        _albumController.text = destination.customAlbumName ?? '';
      }
      final trimmedAlbum = _albumController.text.trim();
      final savedAlbum = destination.customAlbumName?.trim() ?? '';
      final canSaveAlbum = trimmedAlbum != savedAlbum;
      final hasCustomDestination =
          destination.isSafFolder || savedAlbum.isNotEmpty;
      final platform = ParfaitTheme.of(context).platform;
      final isIOS = platform == TargetPlatform.iOS;
      final isDesktop = isDesktopPlatform(platform);
      return [
        SettingsGroup(
          setting: Setting.saveLocationAlbum,
          children: [
            SettingsChoiceTile(
              title: Text(
                isDesktop
                    ? context.l10n.saveLocationDesktopFolder
                    : context.l10n.saveLocationAlbum,
              ),
              selected: !destination.isSafFolder,
              onTap: () => unawaited(_selectBuiltin()),
            ),
            // The field and its save are one row.
            SettingsGroupContent(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ParfaitTextField(
                    controller: _albumController,
                    labelText: isDesktop
                        ? context.l10n.saveLocationDesktopCustomSubfolder
                        : context.l10n.saveLocationCustomAlbum,
                    helperText: context.l10n.saveLocationCustomAlbumHint,
                    maxLength: 64,
                    onChanged: (value) => setState(
                      () => _albumDirty =
                          value != (destination.customAlbumName ?? ''),
                    ),
                  ),
                  const SizedBox(height: ParfaitSpacing.sm),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: ParfaitButton.primary(
                      onPressed: canSaveAlbum ? _saveAlbum : null,
                      child: Text(context.l10n.save),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (!isIOS)
          SettingsGroup(
            setting: Setting.saveLocationSafFolder,
            children: [
              SettingsChoiceTile(
                title: Text(
                  isDesktop
                      ? context.l10n.saveLocationDesktopCustomFolder
                      : context.l10n.saveLocationSafFolder,
                ),
                selected: destination.isSafFolder,
                onTap: _pickSafFolder,
              ),
              if (destination.isSafFolder)
                _PickedSafFolderTile(
                  rawUri: destination.safTreeUri ?? '',
                  isDesktop: isDesktop,
                ),
            ],
          ),
        if (hasCustomDestination)
          SettingsGroup(
            children: [
              SettingsActionTile(
                icon: UiIcons.reset,
                title: Text(context.l10n.restoreDefault),
                onTap: () => unawaited(_resetDestination()),
              ),
            ],
          ),
      ];
    },
  );

  Future<void> _pickSafFolder() async {
    final uri = await _pickSafTree(context, ref, context.l10n.saveLocation);
    if (uri == null || !mounted) return;
    final saved = await _saveDestination(DownloadDestination.safFolder(uri));
    if (saved && mounted) {
      if (_albumDirty) {
        setState(() => _albumDirty = _albumController.text.trim().isNotEmpty);
      }
      showAppSnackBar(context, context.l10n.saved);
    }
  }
}

Future<String?> _pickSafTree(
  BuildContext context,
  WidgetRef ref,
  String action,
) async {
  try {
    return await ref.read(safTreePickerProvider).pickTree();
  } on Object catch (error, stack) {
    if (context.mounted) {
      showErrorSnackBar(context, action: action, error: error, stack: stack);
    }
    return null;
  }
}

/// Dedicated folder selector for novel `.txt` exports: either follows the
/// global save location or binds an independent SAF/custom folder so image
/// downloads can stay in the system album.
class NovelDestinationPage extends ConsumerWidget {
  const NovelDestinationPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'novelExportLocation',
    childrenBuilder: (context, ref, settings) {
      final isDesktop = isDesktopPlatform(ParfaitTheme.of(context).platform);
      final novelUri = settings.novelExportSafTreeUri;
      final hasCustom = novelUri != null && novelUri.isNotEmpty;

      Future<void> saveNovelFolder(String? uri) async {
        final saved = await persistSettings(
          context,
          () =>
              ref.read(settingsProvider.notifier).setNovelExportSafTreeUri(uri),
        );
        if (saved && context.mounted) {
          showAppSnackBar(context, context.l10n.saved);
        }
      }

      Future<void> pickNovelFolder() async {
        final uri = await _pickSafTree(
          context,
          ref,
          context.l10n.novelExportLocation,
        );
        if (uri == null || uri.trim().isEmpty || !context.mounted) return;
        await saveNovelFolder(uri);
      }

      return [
        SettingsGroup(
          setting: Setting.novelExportFollowDownload,
          children: [
            SettingsChoiceTile(
              title: Text(context.l10n.novelExportFollowDownload),
              subtitle: Text(
                novelExportDefaultLabel(
                  context,
                  globalDestination: settings.downloadDestination,
                ),
              ),
              selected: !hasCustom,
              onTap: () => unawaited(saveNovelFolder(null)),
            ),
          ],
        ),
        SettingsGroup(
          setting: Setting.novelExportCustomFolder,
          children: [
            SettingsChoiceTile(
              title: Text(context.l10n.novelExportCustomFolder),
              selected: hasCustom,
              onTap: () => unawaited(pickNovelFolder()),
            ),
            if (hasCustom)
              _PickedSafFolderTile(rawUri: novelUri, isDesktop: isDesktop),
          ],
        ),
        if (hasCustom)
          SettingsGroup(
            children: [
              SettingsActionTile(
                icon: UiIcons.reset,
                title: Text(context.l10n.restoreDefault),
                onTap: () => unawaited(saveNovelFolder(null)),
              ),
            ],
          ),
      ];
    },
  );
}

class _PickedSafFolderTile extends StatelessWidget {
  const _PickedSafFolderTile({required this.rawUri, required this.isDesktop});

  final String rawUri;
  final bool isDesktop;

  Future<void> _copy(BuildContext context, String copiedMessage) async {
    if (rawUri.isEmpty) return;
    await copyToClipboard(context, rawUri, message: copiedMessage);
  }

  @override
  Widget build(BuildContext context) {
    final isBookmark = isMacosSecurityBookmark(rawUri);
    final copiedMessage = isDesktop
        ? context.l10n.saveLocationPathCopied
        : context.l10n.saveLocationUriCopied;
    void copyPath() => unawaited(_copy(context, copiedMessage));
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: isBookmark
          ? null
          : (details) => unawaited(
              showDisplayActions(
                context,
                position: details.globalPosition,
                kind: details.kind,
                onLongPress: copyPath,
                actions: [
                  DisplayAction(
                    icon: AppIcons.copy,
                    label: context.l10n.copy,
                    onSelected: copyPath,
                  ),
                ],
              ),
            ),
      child: ParfaitRow(
        leading: const Icon(UiIcons.checkCircle),
        selected: true,
        title: Text(safTreeDisplayName(context.l10n, rawUri)),
        subtitle: isBookmark
            ? null
            : Text(rawUri, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: isBookmark
            ? null
            : ParfaitButton.iconCircle(
                tooltip: context.l10n.copy,
                icon: AppIcons.copy,
                onPressed: copyPath,
              ),
        onLongPress: isBookmark ? null : copyPath,
      ),
    );
  }
}
