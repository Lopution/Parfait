import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/layout/app_breakpoints.dart';
import '../../app/motion/app_overlays.dart';
import '../../app/motion/reveal.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/widgets/app_dialog.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/replica_button.dart';
import '../../app/widgets/app_spinner.dart';
import '../../app/widgets/replica_scaffold.dart';
import '../../app/widgets/replica_switch_tile.dart';
import '../../app/widgets/scrollable_form_shell.dart';
import '../../app/widgets/settings/settings_group.dart';
import '../../app/widgets/settings_load_error.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../core/auth/account.dart';
import '../../core/auth/account_store.dart';
import '../../core/auth/account_transfer.dart';
import '../../core/auth/account_transfer_service.dart';
import '../../core/auth/pkce.dart';
import '../../core/i18n/replica_language.dart';
import '../../core/logging/crash_log.dart';
import '../../core/navigation/home_destination.dart';
import '../../core/network/compat/network_contracts.dart' as network_contracts;
import '../../core/network/compat/network_providers.dart';
import '../../core/platform/intent_router.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/lookup.dart';
import '../../l10n/context.dart';
import '../../app/icons/app_icons.dart';

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({
    super.key,
    this.isFirst = false,
    this.returnToHomeOnSuccess = false,
    this.onRegister,
    this.onLogin,
    this.onClipboardLogin,
    this.callback,
  });

  final bool isFirst;

  /// Startup/onboarding login is a gate route.  Once the WebView reports a
  /// confirmed account, remove the gate stack so the rebuilt StartupGate can
  /// show Home immediately.  Settings keeps this false so adding an account
  /// does not unexpectedly close the settings flow.
  final bool returnToHomeOnSuccess;
  final VoidCallback? onRegister;
  final VoidCallback? onLogin;
  final VoidCallback? onClipboardLogin;
  final AccountCallbackRoute? callback;

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  NetworkMode _networkMode = NetworkMode.automatic;
  NetworkMode _preferredCompatMode = NetworkMode.automatic;
  bool _help = false;
  bool _clipboardBusy = false;
  bool _callbackBusy = false;

  /// Where a successful login lands: the user's start page.
  String get _homeStart =>
      homeStartDestination(ref.read(settingsProvider).value).rootPath;

  @override
  void initState() {
    super.initState();
    _networkMode = switch (ref.read(networkAccessPolicyProvider).mode) {
      network_contracts.NetworkMode.automatic => NetworkMode.automatic,
      network_contracts.NetworkMode.directOnly => NetworkMode.directOnly,
      network_contracts.NetworkMode.compatPrefer => NetworkMode.compatPrefer,
    };
    if (_networkMode != NetworkMode.directOnly) {
      _preferredCompatMode = _networkMode;
    }
    if (widget.callback != null) {
      _callbackBusy = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_handleExternalCallback());
      });
    }
  }

  void _finishLoginSuccess({
    required bool hadUsableAccount,
    bool fallbackToHomeWhenUnpoppable = false,
  }) {
    if (!mounted) return;
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      if (widget.returnToHomeOnSuccess ||
          (!hadUsableAccount && fallbackToHomeWhenUnpoppable)) {
        router.go(_homeStart);
      } else if (router.canPop()) {
        // Add account: return directly to the route that pushed login (NAV-23).
        router.pop();
      } else if (fallbackToHomeWhenUnpoppable) {
        router.go(_homeStart);
      }
      return;
    }
    if (hadUsableAccount && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handleExternalCallback() async {
    final callback = widget.callback;
    if (callback == null) return;
    final hadUsableAccount =
        ref.read(accountStoreProvider).value?.usableCurrent != null;
    try {
      final uri = Uri(
        scheme: 'pixiv',
        host: 'account',
        queryParameters: {
          'code': callback.code,
          if (callback.state != null) 'state': callback.state!,
        },
      );
      final service = ref.read(oauthServiceProvider);
      final parsed = service.validateRedirect(uri);
      switch (parsed) {
        case PixivCallbackCode(:final code):
          try {
            final result = await service.exchangeCode(code);
            if (!mounted) return;
            await ref
                .read(accountStoreProvider.notifier)
                .upsertAccount(
                  Account(
                    id: result.accountId,
                    userId: result.profile.userId,
                    name: result.profile.name,
                    mailAddress: result.profile.mailAddress,
                    profileImageUrl: result.profile.profileImageUrl,
                    isPremium: result.profile.isPremium,
                  ),
                  result.credential,
                  // Leaving the page cancels the login, as in the WebView.
                  stillWanted: () => mounted,
                );
            _finishLoginSuccess(
              hadUsableAccount: hadUsableAccount,
              fallbackToHomeWhenUnpoppable: true,
            );
          } on Object catch (error, stackTrace) {
            if (mounted) {
              showErrorSnackBar(
                context,
                action: context.l10n.loginFailed,
                error: error,
                stack: stackTrace,
              );
            }
          }
        case PixivCallbackInvalid(:final reason):
          // The reason is a developer diagnostic, not copy — it goes to the
          // crash log and the SnackBar stays a plain sentence.
          CrashLog.record(StateError('login callback invalid: $reason'));
          if (mounted) {
            showAppSnackBar(context, context.l10n.loginCallbackInvalid);
          }
        case PixivCallbackOther():
          break;
      }
    } finally {
      if (mounted) setState(() => _callbackBusy = false);
    }
  }

  Future<void> _openLoginWebview({bool create = false}) async {
    final acknowledged =
        ref.read(settingsProvider).value?.loginProxyNoticeAcknowledged ?? false;
    if (!acknowledged) {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (context) => AppAlertDialog(
          title: Text(context.l10n.loginProxyNoticeTitle),
          content: Text(context.l10n.loginProxyNoticeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.loginProxyNoticeCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.loginProxyNoticeContinue),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      unawaited(
        ref.read(settingsProvider.notifier).acknowledgeLoginProxyNotice(),
      );
    }
    if (!mounted) return;
    // R7 was cancelled: the first login always goes through the WebView
    // page (C16). The native interception entry is removed.
    final result = await context.push<bool>(
      Uri(
        path: '/login/web',
        queryParameters: create ? {'create': 'true'} : null,
      ).toString(),
    );
    if (!mounted || result != true) return;
    if (widget.returnToHomeOnSuccess) {
      // The account store is updated before the WebView pops.  Popping the
      // onboarding/login routes now lets StartupGate rebuild to Home
      // without leaving the user stranded on a stale login surface.
      context.go(_homeStart);
    } else if (context.canPop()) {
      // Add account: back to the page that opened the login. A login at
      // the stack's base is the gate's to leave.
      context.pop();
    }
  }

  void _persistNetworkMode(NetworkMode mode) {
    unawaited(() async {
      try {
        await ref.read(settingsProvider.notifier).setNetworkMode(mode);
      } on Object catch (error) {
        if (!mounted) return;
        showErrorSnackBar(
          context,
          action: _loginText('settingsWriteFailed'),
          error: error,
        );
      }
    }());
  }

  void _importFromClipboard() {
    if (_clipboardBusy || _callbackBusy) return;
    final hadUsableAccount =
        ref.read(accountStoreProvider).value?.usableCurrent != null;
    final present = deferAppSnackBarPresenter(context);
    final importedMessage = _loginText('accountTransferImported');
    final replacedMessage = _loginText('accountTransferClipboardReplaced');
    setState(() => _clipboardBusy = true);
    unawaited(() async {
      try {
        final result = await ref
            .read(accountTransferServiceProvider)
            .importFromClipboard();
        if (!mounted) return;
        present(importedMessage);
        if (!result.clipboardCleared) {
          present(replacedMessage, replaceCurrent: false);
        }
        _finishLoginSuccess(hadUsableAccount: hadUsableAccount);
      } on AccountTransferException catch (error) {
        if (mounted) {
          showAppSnackBar(context, _loginTransferErrorText(error.code));
        }
      } finally {
        if (mounted) setState(() => _clipboardBusy = false);
      }
    }());
  }

  String _loginText(String key) => l10nLookup(context.l10n, key);

  String _loginTransferErrorText(AccountTransferErrorCode code) {
    final key = switch (code) {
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
      AccountTransferErrorCode.storageFailure =>
        'accountTransferStorageFailure',
    };
    return _loginText(key);
  }

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(settingsProvider)
        .when(
          loading: () => const ReplicaScaffold(child: FeedLoading()),
          error: (error, _) => ReplicaScaffold(
            child: SettingsLoadError(
              error: error,
              onRetry: () => ref.read(settingsProvider.notifier).reload(),
            ),
          ),
          data: (settings) => _buildSettings(context, settings),
        );
  }

  Widget _buildSettings(BuildContext context, AppSettings settings) {
    final language = ReplicaLanguage.fromTag(settings.languageTag);
    String text(String key) => l10nLookupFor(language.locale, key);
    final onClipboardLogin = widget.onClipboardLogin ?? _importFromClipboard;
    final title = Text(
      text('loginTitle'),
      textAlign: TextAlign.center,
      style: Theme.of(
        context,
      ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
    );

    final inlineTitle =
        widget.isFirst ||
        MediaQuery.sizeOf(context).width >= AppBreakpoints.expanded;

    return ScrollableFormShell(
      brandGlow: true,
      title: inlineTitle ? null : title,
      // First-run onboarding and wide/desktop viewports keep the heading
      // inside the scrollable centered form group so it never strands at the
      // top window edge.
      header: inlineTitle ? title : const SizedBox.shrink(),
      content: _buildNetworkOptions(context, text: text),
      primaryAction: _buildMainActions(text),
      secondary: _buildSecondary(
        context,
        text: text,
        onClipboardLogin: onClipboardLogin,
      ),
    );
  }

  Widget _buildNetworkOptions(
    BuildContext context, {
    required String Function(String) text,
  }) {
    final tokens = FuncSemanticTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsCard(
          child: ReplicaSwitchTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: FuncSpacing.lg,
              vertical: FuncSpacing.sm,
            ),
            value: _networkMode != NetworkMode.directOnly,
            title: _buildNetworkTitle(context, text),
            onTap: _toggleNetworkMode,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: FuncSpacing.sm),
          child: Text(text('loginProxyNoticeBody'), style: tokens.caption),
        ),
      ],
    );
  }

  /// The register/login row is the page's primary action and stays in place
  /// regardless of the help toggle — `_help` only reveals the network
  /// compatibility note below it, it never replaces this row.
  Widget _buildMainActions(String Function(String) text) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_callbackBusy)
          const Padding(
            padding: EdgeInsets.only(bottom: FuncSpacing.md),
            child: AppSpinner(size: 20, strokeWidth: 2),
          ),
        Row(
          children: [
            Expanded(
              child: ReplicaButton(
                label: text('register'),
                outlined: true,
                onPressed: _callbackBusy
                    ? null
                    : widget.onRegister ??
                          () => _openLoginWebview(create: true),
              ),
            ),
            const SizedBox(width: FuncSpacing.lg),
            Expanded(
              child: ReplicaButton(
                label: text('login'),
                onPressed: _callbackBusy
                    ? null
                    : widget.onLogin ?? () => _openLoginWebview(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSecondary(
    BuildContext context, {
    required String Function(String) text,
    required VoidCallback onClipboardLogin,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Reveal(
          child: _help
              ? Padding(
                  padding: const EdgeInsets.only(bottom: FuncSpacing.md),
                  child: Text(
                    text('networkCompatibilityHint'),
                    style: FuncSemanticTokens.of(context).body.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : null,
        ),
        // Clipboard import is an action (idle/busy/success/error): while
        // busy the button is disabled and its label carries a small
        // progress indicator. A quiet text action, so the register/login
        // pair above stays the main one.
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          onPressed: _clipboardBusy || _callbackBusy ? null : onClipboardLogin,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_clipboardBusy) ...[
                const AppSpinner(size: 16, strokeWidth: 2),
                const SizedBox(width: FuncSpacing.sm),
              ],
              Flexible(
                child: Text(
                  text('useLoginWithClipboard'),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: FuncSpacing.sm),
        // The clipboard risk note, shared with the settings export dialog.
        Text(
          text('accountTransferWarning'),
          textAlign: TextAlign.center,
          style: FuncSemanticTokens.of(context).caption,
        ),
        const SizedBox(height: FuncSpacing.md),
        Text(
          text('loginAgree'),
          textAlign: TextAlign.center,
          style: FuncSemanticTokens.of(context).body,
        ),
        TextButton(
          onPressed: () => context.push<void>('/user-agreement'),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.primary,
            padding: const EdgeInsets.symmetric(horizontal: FuncSpacing.sm),
            minimumSize: const Size(
              kMinInteractiveDimension,
              kMinInteractiveDimension,
            ),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          child: Text(
            text('userAgreement'),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildNetworkTitle(
    BuildContext context,
    String Function(String) text,
  ) {
    return Row(
      children: [
        Flexible(
          child: Text(
            text('networkCompatibility'),
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: FuncSpacing.sm),
        IconButton(
          onPressed: () => setState(() => _help = !_help),
          tooltip: text('networkCompatibility'),
          icon: Icon(
            AppIcons.info,
            color: Theme.of(context).colorScheme.primary,
          ),
          iconSize: 20,
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
        ),
      ],
    );
  }

  void _toggleNetworkMode() {
    if (_callbackBusy) return;
    setState(() {
      if (_networkMode != NetworkMode.directOnly) {
        _preferredCompatMode = _networkMode;
        _networkMode = NetworkMode.directOnly;
      } else {
        _networkMode = _preferredCompatMode;
      }
    });
    ref.read(networkAccessPolicyProvider).setMode(switch (_networkMode) {
      NetworkMode.automatic => network_contracts.NetworkMode.automatic,
      NetworkMode.directOnly => network_contracts.NetworkMode.directOnly,
      NetworkMode.compatPrefer => network_contracts.NetworkMode.compatPrefer,
    });
    _persistNetworkMode(_networkMode);
  }
}
