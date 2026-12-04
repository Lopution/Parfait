import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/motion/app_overlays.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_dialog.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../core/backup/backup_envelope.dart';
import '../../../core/backup/backup_service.dart';
import '../../../core/platform/saf_tree.dart';
import '../../../core/share/share_service.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../settings_catalog.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/icons/app_icons.dart';

/// Platform file open for backup import. Behind a provider so widget tests
/// can inject bytes without a platform file picker.
final backupFilePickerProvider = Provider<Future<List<int>?> Function()>((ref) {
  final picker = ref.watch(documentPickerProvider);
  return () async {
    final picked = await picker.pickDocument(
      label: 'JSON',
      extensions: const ['json'],
      mimeTypes: const [BackupEnvelope.mimeType],
      maxBytes: BackupEnvelope.maxEncodedLength,
    );
    return picked?.bytes;
  };
});

/// Export/import entry for the `pixivfunc.backup.v1` document. Export delegates
/// to [BackupService]: Android SAF tree streaming, desktop folder picker, or
/// iOS share sheet via a temporary file; import parses the file, asks for the
/// merge/overwrite strategy explicitly, then applies through [BackupService].
class BackupSettingsPage extends ConsumerStatefulWidget {
  const BackupSettingsPage({super.key});

  @override
  ConsumerState<BackupSettingsPage> createState() => _BackupSettingsPageState();
}

class _BackupSettingsPageState extends ConsumerState<BackupSettingsPage> {
  bool _busy = false;

  Future<void> _export({Rect? sharePositionOrigin}) async {
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(backupServiceProvider)
          .export(sharePositionOrigin: sharePositionOrigin);
      if (!mounted || result == null) return;
      showAppSnackBar(context, context.l10n.backupExported(result.fileName));
    } on Object catch (error) {
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.backupExportFailed,
          error: error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final List<int>? bytes;
    try {
      bytes = await ref.read(backupFilePickerProvider)();
    } on DocumentTooLargeException catch (error) {
      if (mounted) {
        showAppSnackBar(
          context,
          context.l10n.errorWithReason(
            context.l10n.backupImportFailed,
            context.l10n.importFileTooLarge(error.maxMegabytes),
          ),
        );
      }
      return;
    } on Object catch (error) {
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.backupImportFailed,
          error: error,
        );
      }
      return;
    }
    if (!mounted || bytes == null) return;
    final BackupEnvelope envelope;
    try {
      envelope = BackupEnvelope.parse(bytes);
    } on BackupImportException catch (error) {
      // `publicMessage` is crafted user-facing copy, not raw error text.
      final message = error.publicMessage;
      showAppSnackBar(
        context,
        context.l10n.errorWithReason(context.l10n.backupImportInvalid, message),
      );
      return;
    }
    final strategy = await _pickStrategy(envelope);
    if (strategy == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(backupServiceProvider)
          .apply(envelope, strategy);
      if (mounted) {
        showAppSnackBar(
          context,
          context.l10n.backupImportDone(
            result.tagsChanged,
            result.usersChanged,
            result.workMutesChanged,
            result.historyRows,
          ),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.backupImportFailed,
          error: error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Merge/overwrite is an explicit two-step choice — never implied (R7):
  /// step 1 picks the strategy among equal-weight options (继续 stays
  /// disabled until a pick), step 2 confirms against the consequence
  /// restated in the title. Both strategies share the same confirm weight —
  /// the old single dialog nudged towards overwrite with the only filled
  /// action.
  Future<BackupImportStrategy?> _pickStrategy(BackupEnvelope envelope) async {
    final l10n = context.l10n;
    final strategy = await showAppDialog<BackupImportStrategy>(
      context: context,
      builder: (dialogContext) => _BackupStrategyChoiceDialog(
        summary: l10n.backupImportPrompt(
          envelope.muteTags.length,
          envelope.muteUsers.length,
          envelope.muteWorks.length,
          envelope.history.length,
          envelope.accountId ?? '—',
        ),
      ),
    );
    if (strategy == null || !mounted) return null;
    return _confirmStrategy(envelope, strategy);
  }

  /// Step 2 restates the picked consequence in the title; overwrite explains
  /// in the body that local history, mute lists and settings will be replaced.
  Future<BackupImportStrategy?> _confirmStrategy(
    BackupEnvelope envelope,
    BackupImportStrategy strategy,
  ) {
    final l10n = context.l10n;
    return showAppDialog<BackupImportStrategy>(
      context: context,
      builder: (dialogContext) => AppAlertDialog(
        // Landscape/大字号下标题+说明+按钮可能超过弹窗高度——可滚动避免溢出。
        scrollable: true,
        title: Text(switch (strategy) {
          BackupImportStrategy.merge => l10n.backupImportMergeConfirmTitle(
            envelope.muteTags.length,
            envelope.muteUsers.length,
            envelope.muteWorks.length,
            envelope.history.length,
          ),
          BackupImportStrategy.overwrite =>
            l10n.backupImportOverwriteConfirmTitle,
        }),
        content: switch (strategy) {
          BackupImportStrategy.merge => null,
          BackupImportStrategy.overwrite => Text(
            l10n.backupImportOverwriteNote,
          ),
        },
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          ParfaitButton.primary(
            onPressed: () => Navigator.pop(dialogContext, strategy),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(l10n.backupSettings),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
          ),
          children: [
            // The page title already names the only group.
            SettingsGroup(
              children: [
                Builder(
                  builder: (tileContext) => SettingsActionTile(
                    icon: AppIcons.fileImport,
                    setting: Setting.backupExport,
                    enabled: !_busy,
                    onTap: () => _export(
                      sharePositionOrigin: shareOriginOf(tileContext),
                    ),
                  ),
                ),
                SettingsActionTile(
                  icon: AppIcons.folderOpen,
                  setting: Setting.backupImport,
                  enabled: !_busy,
                  onTap: _import,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Step 1 of the import flow: file summary plus the two equal-weight
/// strategy options. The same [showAppDialog] presentation serves mobile
/// and desktop, so the action order is identical on both.
/// The options are [SettingsChoiceTile]s, the project's single-choice row.
class _BackupStrategyChoiceDialog extends StatefulWidget {
  const _BackupStrategyChoiceDialog({required this.summary});

  final String summary;

  @override
  State<_BackupStrategyChoiceDialog> createState() =>
      _BackupStrategyChoiceDialogState();
}

class _BackupStrategyChoiceDialogState
    extends State<_BackupStrategyChoiceDialog> {
  BackupImportStrategy? _selected;

  Widget _option({
    required BackupImportStrategy value,
    required String title,
    required String hint,
  }) {
    return SettingsChoiceTile(
      contentPadding: EdgeInsets.zero,
      selected: _selected == value,
      title: Text(title),
      subtitle: Text(hint),
      onTap: () => setState(() => _selected = value),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppAlertDialog(
      // Same landscape/大字号 overflow guard as the confirm step.
      scrollable: true,
      title: Text(l10n.backupImportStrategyTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.summary),
          const SizedBox(height: FuncSpacing.sm),
          _option(
            value: BackupImportStrategy.merge,
            title: l10n.backupMerge,
            hint: l10n.backupMergeHint,
          ),
          _option(
            value: BackupImportStrategy.overwrite,
            title: l10n.backupOverwrite,
            hint: l10n.backupOverwriteHint,
          ),
        ],
      ),
      actions: [
        ParfaitButton.quiet(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        ParfaitButton.primary(
          onPressed: _selected == null
              ? null
              : () => Navigator.pop(context, _selected),
          child: Text(l10n.continueAction),
        ),
      ],
    );
  }
}
