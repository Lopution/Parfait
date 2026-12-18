import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/app_overlays.dart';
import '../../../app/motion/removal.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/person_avatar.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/confirm_dialog.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../app/widgets/settings_load_error.dart';
import '../../../core/auth/account.dart';
import '../../../core/auth/account_store.dart';
import '../../../core/auth/account_transfer.dart';
import '../../../core/auth/account_transfer_service.dart';
import '../../../core/errors/error_category.dart';
import '../../../core/settings/server_display_settings.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

String _accountSubtitle(BuildContext context, Account account) =>
    context.l10n.labelValue(context.l10n.accountId, account.id);

Widget _accountAvatar(Account? account) {
  final url = account?.profileImageUrl;
  return SizedBox.square(
    dimension: 58,
    child: PersonAvatar(
      imageUrl: url == null || url.isEmpty ? null : url,
      radius: 29,
    ),
  );
}

class AccountSettingsPage extends ConsumerStatefulWidget {
  const AccountSettingsPage({super.key});

  @override
  ConsumerState<AccountSettingsPage> createState() =>
      _AccountSettingsPageState();
}

class _AccountSettingsPageState extends ConsumerState<AccountSettingsPage> {
  final _removals = RemovalController();

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  /// Id of the account a switch is committing to, or null when idle.
  /// `switchAccount` is an action write (metadata save + network session
  /// reset), not an instant toggle — the target row spins and every row's
  /// tap/remove affordances disable while it runs so a second switch or a
  /// remove cannot race the commit.
  String? _switchingTo;
  bool _removing = false;
  bool get _busy => _switchingTo != null || _removing;

  Future<void> _switchTo(Account account) async {
    if (_busy) return;
    setState(() => _switchingTo = account.id);
    try {
      await persistSettings(
        context,
        () => ref.read(accountStoreProvider.notifier).switchAccount(account.id),
      );
    } finally {
      if (mounted) setState(() => _switchingTo = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountStoreProvider);
    return SettingsPageScaffold(
      title: context.l10n.accountManagement,
      wrapNarrowBody: false,
      actions: [
        ParfaitButton.iconCircle(
          tooltip: context.l10n.addAccount,
          icon: UiIcons.add,
          onPressed: () => openLogin(context),
        ),
      ],
      body: accounts.when(
        loading: () => const FeedLoading(),
        error: (error, _) => SettingsLoadError(
          error: error,
          onRetry: () => ref.read(accountStoreProvider.notifier).reload(),
          messageKey: 'accountReadFailed',
        ),
        data: (state) => state.status == AccountStatus.failure
            ? SettingsLoadError(
                error: state.error ?? StateError('account state unavailable'),
                onRetry: () => ref.read(accountStoreProvider.notifier).reload(),
                messageKey: 'accountReadFailed',
              )
            : state.accounts.isEmpty
            ? Center(child: Text(context.l10n.noAccounts))
            : settingsNarrowBody(
                RemovalScope(
                  controller: _removals,
                  child: ListView(
                    padding: const EdgeInsets.only(
                      top: ParfaitSpacing.sm,
                      bottom: ParfaitSpacing.xl,
                    ),
                    children: [
                      SettingsGroup(
                        title: Text(context.l10n.accountSignedIn),
                        children: [
                          for (final account in state.accounts)
                            Removable(
                              id: account.id,
                              child: ParfaitRow(
                                selected: state.currentId == account.id,
                                hasSelectedState: true,
                                leading: _accountAvatar(account),
                                title: Text(account.name),
                                subtitle: Text(
                                  _accountSubtitle(context, account),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_switchingTo == account.id)
                                      SettingsRowSpinner(
                                        semanticsLabel:
                                            context.l10n.accountSwitching,
                                      )
                                    else if (state.currentId == account.id)
                                      Icon(
                                        UiIcons.check,
                                        color: ParfaitTheme.of(
                                          context,
                                        ).colors.accentGraphic,
                                      ),
                                    ParfaitButton.iconCircle(
                                      tooltip: context.l10n.removeAccount,
                                      foregroundColor: ParfaitTheme.of(
                                        context,
                                      ).colors.danger,
                                      icon: AppIcons.trash,
                                      onPressed: !_busy
                                          ? () => _confirmRemove(account)
                                          : null,
                                    ),
                                  ],
                                ),
                                onTap: state.currentId == account.id || _busy
                                    ? null
                                    : () => _switchTo(account),
                              ),
                            ),
                          if (state.current != null)
                            SettingsTile(
                              icon: AppIcons.send,
                              setting: Setting.accountTransferExport,
                              onTap: _confirmCopyAccount,
                            ),
                        ],
                      ),
                      if (state.usableCurrent != null)
                        const _ServerDisplaySection(),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Future<void> _confirmRemove(Account account) async {
    if (_busy) return;
    setState(() => _removing = true);
    try {
      final remove = await showAppConfirmDialog(
        context,
        title: context.l10n.removeAccount,
        content: context.l10n.removeAccountConfirm,
        confirmLabel: context.l10n.removeAccount,
        destructive: true,
      );
      if (!remove || !mounted) return;
      // The row leaves first; a failed save brings it back. Confirmed is
      // confirmed: a page closed mid-exit still removes, and its failure
      // still reaches the prompt host taken here.
      final store = ref.read(accountStoreProvider.notifier);
      final reportFailure = deferErrorSnackBar(
        context,
        action: context.l10n.settingsWriteFailed,
      );
      await _removals.playExit([account.id]);
      try {
        await store.removeAccount(account.id);
      } on Object catch (error, stack) {
        reportFailure(error, stack);
        if (mounted) _removals.restore([account.id]);
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  /// Credential export is destructive-adjacent (plaintext tokens on the
  /// system clipboard): the entry is a visible tile, and this dialog carries
  /// the warning before any byte is copied.
  Future<void> _confirmCopyAccount() async {
    final l10n = context.l10n;
    final choice = await showAppDialog<String>(
      context: context,
      builder: (context) => ParfaitDialog(
        title: Text(l10n.accountTransferExportTitle),
        content: Text(l10n.accountTransferWarning),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(context, 'token'),
            child: Text(l10n.accountTransferExportToken),
          ),
          ParfaitButton.primary(
            onPressed: () => Navigator.pop(context, 'envelope'),
            child: Text(l10n.copy),
          ),
        ],
      ),
    );
    if (choice != null && mounted) {
      _copyAccount(asRefreshToken: choice == 'token');
    }
  }

  void _copyAccount({bool asRefreshToken = false}) {
    unawaited(() async {
      try {
        final service = ref.read(accountTransferServiceProvider);
        if (asRefreshToken) {
          await service.exportRefreshTokenToClipboard();
        } else {
          await service.exportCurrentToClipboard();
        }
        if (!mounted) return;
        showAppSnackBar(
          context,
          asRefreshToken
              ? context.l10n.accountTransferTokenCopied
              : context.l10n.accountTransferCopied,
        );
        // Android <13 cannot mark the clipboard entry as sensitive; the
        // credential sits in the system clipboard in plaintext. Never do
        // this silently (R4: 安全降级，不能静默少做一件事).
        final capabilities = await ref
            .read(transferClipboardProvider)
            .capabilities();
        if (!capabilities.sensitiveMarkSupported && mounted) {
          showAppSnackBar(
            context,
            context.l10n.accountTransferSensitiveWarning,
            duration: const Duration(seconds: 5),
            replaceCurrent: false,
          );
        }
      } on AccountTransferException catch (error) {
        if (!mounted) return;
        showAppSnackBar(context, _transferErrorText(context, error.code));
      } on Object catch (error, stack) {
        if (!mounted) return;
        showErrorSnackBar(
          context,
          action: context.l10n.accountTransferExportTitle,
          error: error,
          stack: stack,
        );
      }
    }());
  }
}

String _transferErrorText(
  BuildContext context,
  AccountTransferErrorCode code,
) => settingsText(context, switch (code) {
  AccountTransferErrorCode.corrupt => 'accountTransferCorrupt',
  AccountTransferErrorCode.credentialInvalid =>
    'accountTransferCredentialInvalid',
  AccountTransferErrorCode.verificationUnavailable =>
    'accountTransferVerificationUnavailable',
  AccountTransferErrorCode.noUsableAccount => 'accountTransferNoAccount',
  AccountTransferErrorCode.credentialUnavailable =>
    'accountTransferCredentialUnavailable',
  AccountTransferErrorCode.clipboardUnavailable =>
    'accountTransferClipboardUnavailable',
  AccountTransferErrorCode.storageFailure => 'accountTransferStorageFailure',
});

/// Server-authoritative display preferences of the current account. The
/// toggles update optimistically through [ServerDisplaySettingsController]
/// and roll back with a visible error when the server edit fails.
class _ServerDisplaySection extends ConsumerWidget {
  const _ServerDisplaySection();

  Future<void> _write(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function(ServerDisplaySettingsController) action,
  ) {
    return persistSettings(
      context,
      () => action(ref.read(serverDisplaySettingsProvider.notifier)),
      failureMessageKey: 'serverDisplayWriteFailed',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(serverDisplaySettingsProvider);
    return SettingsGroup(
      setting: Setting.serverDisplay,
      title: Text(context.l10n.serverDisplaySettings),
      children: settings.when(
        loading: () => const [
          SettingsGroupContent(child: Center(child: ParfaitSpinner())),
        ],
        error: (error, _) => [
          SettingsActionTile(
            icon: UiIcons.errorOutline,
            title: Text(context.l10n.serverDisplayLoadFailed),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(errorCategoryText(context, categorizeError(error))),
                FailureReport(
                  action: context.l10n.serverDisplayLoadFailed,
                  error: error,
                ),
              ],
            ),
            trailing: ParfaitButton.quiet(
              onPressed: () => ref.invalidate(serverDisplaySettingsProvider),
              child: Text(context.l10n.retry),
            ),
          ),
        ],
        data: (value) => [
          SettingsControl(
            title: Text(context.l10n.serverShowAi),
            value: value.showAi,
            onChanged: (v) =>
                _write(context, ref, (controller) => controller.setShowAi(v)),
          ),
          SettingsControl(
            title: Text(context.l10n.serverRestrictedMode),
            value: value.restrictedMode,
            onChanged: (v) => _write(
              context,
              ref,
              (controller) => controller.setRestrictedMode(v),
            ),
          ),
        ],
      ),
    );
  }
}
