import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/motion/app_overlays.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../core/backup/backup_envelope.dart';
import '../../../core/backup/backup_service.dart';
import '../../../core/network/data_worker.dart';
import '../../../core/platform/saf_tree.dart';
import '../../../core/share/share_service.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_page_scaffold.dart';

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

enum _BackupOp { export, import }

class _BackupSettingsPageState extends ConsumerState<BackupSettingsPage> {
  _BackupOp? _busyOp;
  bool _runningIo = false;

  void _reportFailure(String action, Object error) {
    if (mounted) showErrorSnackBar(context, action: action, error: error);
  }

  Future<void> _export({Rect? sharePositionOrigin}) async {
    if (_busyOp != null) return;
    final l10n = context.l10n;
    setState(() {
      _busyOp = _BackupOp.export;
      _runningIo = true;
    });
    try {
      final result = await ref
          .read(backupServiceProvider)
          .export(sharePositionOrigin: sharePositionOrigin);
      if (mounted && result != null) {
        showAppSnackBar(context, l10n.backupExported(result.fileName));
      }
    } on Object catch (error) {
      _reportFailure(l10n.backupExportFailed, error);
    } finally {
      if (mounted) {
        setState(() {
          _busyOp = null;
          _runningIo = false;
        });
      }
    }
  }

  Future<void> _import() async {
    if (_busyOp != null) return;
    final l10n = context.l10n;
    setState(() {
      _busyOp = _BackupOp.import;
      _runningIo = true;
    });
    try {
      final List<int>? bytes;
      try {
        bytes = await ref.read(backupFilePickerProvider)();
      } on DocumentTooLargeException catch (error) {
        if (mounted) {
          showAppSnackBar(
            context,
            l10n.errorWithReason(
              l10n.backupImportFailed,
              l10n.importFileTooLarge(error.maxMegabytes),
            ),
          );
        }
        return;
      } on Object catch (error) {
        _reportFailure(l10n.backupImportFailed, error);
        return;
      }
      if (!mounted || bytes == null) return;
      final BackupEnvelope envelope;
      try {
        envelope = await BackupEnvelope.parseOn(
          ref.read(dataWorkerProvider),
          bytes,
        );
      } on BackupImportException catch (error) {
        if (mounted) {
          showAppSnackBar(
            context,
            l10n.errorWithReason(l10n.backupImportInvalid, error.publicMessage),
          );
        }
        return;
      } on Object catch (error) {
        if (!mounted) return;
        _reportFailure(l10n.backupImportFailed, error);
        return;
      }
      if (!mounted) return;
      setState(() => _runningIo = false);
      final strategy = await _pickStrategy(envelope);
      if (strategy == null || !mounted) return;
      setState(() => _runningIo = true);
      try {
        final r = await ref
            .read(backupServiceProvider)
            .apply(envelope, strategy);
        if (mounted) {
          showAppSnackBar(
            context,
            l10n.backupImportDone(
              r.tagsChanged,
              r.usersChanged,
              r.workMutesChanged,
              r.historyRows,
            ),
          );
        }
      } on Object catch (error) {
        _reportFailure(l10n.backupImportFailed, error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyOp = null;
          _runningIo = false;
        });
      }
    }
  }

  /// Merge/overwrite is an explicit two-step choice — never implied (R7):
  /// step 1 picks the strategy among equal-weight options (继续 stays
  /// disabled until a pick), step 2 confirms against the consequence
  /// restated in the title, with Overwrite carrying destructive weight.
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
      builder: (dialogContext) => ParfaitDialog(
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
          if (strategy == BackupImportStrategy.overwrite)
            ParfaitButton.danger(
              onPressed: () => Navigator.pop(dialogContext, strategy),
              child: Text(l10n.backupOverwrite),
            )
          else
            ParfaitButton.primary(
              onPressed: () => Navigator.pop(dialogContext, strategy),
              child: Text(l10n.backupMerge),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SettingsPageScaffold(
    title: context.l10n.backupSettings,
    children: [
      // The page title already names the only group.
      SettingsGroup(
        children: [
          Builder(
            builder: (tileContext) => SettingsActionTile(
              icon: AppIcons.save,
              setting: Setting.backupExport,
              enabled: _busyOp == null,
              trailing: _runningIo && _busyOp == _BackupOp.export
                  ? const SettingsRowSpinner()
                  : null,
              onTap: () =>
                  _export(sharePositionOrigin: shareOriginOf(tileContext)),
            ),
          ),
          SettingsActionTile(
            icon: AppIcons.fileImport,
            setting: Setting.backupImport,
            enabled: _busyOp == null,
            trailing: _runningIo && _busyOp == _BackupOp.import
                ? const SettingsRowSpinner()
                : null,
            onTap: _import,
          ),
        ],
      ),
    ],
  );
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
    return ParfaitDialog(
      // Same landscape/大字号 overflow guard as the confirm step.
      scrollable: true,
      title: Text(l10n.backupImportStrategyTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.summary),
          const SizedBox(height: ParfaitSpacing.sm),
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
