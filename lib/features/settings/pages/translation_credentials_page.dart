import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/widgets/danger_filled_button.dart';
import '../../../app/motion/app_overlays.dart';
import '../../../app/motion/reveal.dart';
import '../../../app/widgets/app_dialog.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../app/widgets/app_spinner.dart';
import '../../../core/translation/translation_service.dart';
import '../../../core/translation/translation_credentials.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/layout/content_widths.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';

class TranslationCredentialsPage extends ConsumerStatefulWidget {
  const TranslationCredentialsPage({super.key, required this.baidu});

  final bool baidu;

  @override
  ConsumerState<TranslationCredentialsPage> createState() =>
      _TranslationCredentialsPageState();
}

class _TranslationCredentialsPageState
    extends ConsumerState<TranslationCredentialsPage> {
  final _appIdController = TextEditingController();
  final _secretController = TextEditingController();
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _modelController = TextEditingController();
  bool _busy = false;
  bool _clearing = false;

  /// Bumped by every save and clear: a read that started before one is
  /// older than the store and must not fill the form.
  int _writes = 0;
  String? _status;
  bool _statusIsError = false;

  /// Pristine snapshot of what the secure store last committed (or the
  /// empty form). While a controller diverges the page is dirty and
  /// leaving asks to discard the draft instead of dropping it silently.
  List<String> _pristine = const [];

  List<TextEditingController> get _controllers => widget.baidu
      ? [_appIdController, _secretController]
      : [_baseUrlController, _apiKeyController, _modelController];

  List<String> _snapshot() => [for (final c in _controllers) c.text];

  bool get _dirty {
    for (var i = 0; i < _controllers.length; i++) {
      if (_controllers[i].text != _pristine[i]) return true;
    }
    return false;
  }

  void _onFieldChanged() {
    // Keep `_dirty` (and therefore PopScope's canPop) current on every
    // keystroke.
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _pristine = List.filled(_controllers.length, '');
    for (final controller in _controllers) {
      controller.addListener(_onFieldChanged);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _appIdController.dispose();
    _secretController.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final writes = _writes;
    try {
      final store = ref.read(translationCredentialStoreProvider);
      // Re-fill the form so a user can verify what is stored. Secret
      // values are filled into the obscured field only; they are never
      // rendered in status messages.
      final List<String>? stored;
      if (widget.baidu) {
        final credentials = await store.readBaidu();
        stored = credentials == null
            ? null
            : [credentials.appId, credentials.secret];
      } else {
        final credentials = await store.readLlm();
        stored = credentials == null
            ? null
            : [
                credentials.baseUrl,
                credentials.apiKey,
                credentials.model ?? '',
              ];
      }
      if (stored == null || !mounted || writes != _writes) return;
      // A field typed into while the read ran keeps the typing.
      for (var i = 0; i < _controllers.length; i++) {
        if (_controllers[i].text == _pristine[i]) {
          _controllers[i].text = stored[i];
        }
      }
      setState(() => _pristine = stored!);
    } on Object {
      if (mounted) {
        setState(() {
          _status = context.l10n.translateCredentialsStoreError;
          _statusIsError = true;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _clearing = false;
      _status = null;
      _statusIsError = false;
    });
    // What is written: typing during the write is a new draft.
    final submitted = _snapshot();
    try {
      final store = ref.read(translationCredentialStoreProvider);
      if (widget.baidu) {
        final appId = _appIdController.text.trim();
        final secret = _secretController.text.trim();
        if (appId.isEmpty || secret.isEmpty) {
          throw const TranslationError('incomplete baidu credentials');
        }
        _writes++;
        await store.writeBaidu(
          BaiduTranslationCredentials(appId: appId, secret: secret),
        );
      } else {
        final baseUrl = _baseUrlController.text.trim();
        final apiKey = _apiKeyController.text.trim();
        final uri = Uri.tryParse(baseUrl);
        if (baseUrl.isEmpty ||
            apiKey.isEmpty ||
            uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty) {
          throw const TranslationError('invalid LLM endpoint');
        }
        final model = _modelController.text.trim();
        _writes++;
        await store.writeLlm(
          LlmTranslationCredentials(
            baseUrl: baseUrl,
            apiKey: apiKey,
            model: model.isEmpty ? null : model,
          ),
        );
      }
      ref.read(translationCredentialsRevisionProvider.notifier).bump();
      if (mounted) {
        setState(() {
          _pristine = submitted;
          _status = context.l10n.translateCredentialsSaved;
          _statusIsError = false;
        });
      }
    } on TranslationError {
      if (mounted) {
        setState(() {
          _status = context.l10n.translateCredentialsInvalid;
          _statusIsError = true;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _status = context.l10n.translateCredentialsStoreError;
          _statusIsError = true;
        });
        // The write may have stored part of it, and it dropped any read
        // still running: read again (typed fields keep their text).
        unawaited(_load());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
    // Destructive-lite: the stored secret is gone for good and must be
    // re-entered before translation works again, so it asks first.
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppAlertDialog(
        title: Text(context.l10n.translateCredentialsClear),
        content: Text(context.l10n.translateCredentialsClearConfirm),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel),
          ),
          DangerFilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.translateCredentialsClear),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _writes++;
    setState(() {
      _busy = true;
      _clearing = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      final store = ref.read(translationCredentialStoreProvider);
      if (widget.baidu) {
        await store.deleteBaidu();
      } else {
        await store.deleteLlm();
      }
      ref.read(translationCredentialsRevisionProvider.notifier).bump();
      if (mounted) {
        // The stored row is gone, so the form must not keep showing the
        // deleted values as if they were still configured.
        if (widget.baidu) {
          _appIdController.clear();
          _secretController.clear();
        } else {
          _baseUrlController.clear();
          _apiKeyController.clear();
          _modelController.clear();
        }
        setState(() {
          _pristine = _snapshot();
          _status = context.l10n.translateCredentialsCleared;
          _statusIsError = false;
        });
      }
    } on TranslationCredentialsStoreException {
      // The delete failed — keep the entered values so the user can
      // retry or copy them out instead of losing input; untouched fields
      // show what storage still holds.
      if (mounted) {
        setState(() {
          _status = context.l10n.translateCredentialsStoreError;
          _statusIsError = true;
        });
        unawaited(_load());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paperSurface = settingsPageSurface(context);
    return guardDraft(
      dirty: _dirty,
      child: ParfaitScaffold(
        backgroundColor: paperSurface,
        appBar: AppTopBar(
          backgroundColor: paperSurface,
          contentWidth: ContentWidths.settings,
          title: Text(
            settingsText(
              context,
              widget.baidu
                  ? 'translateBaiduCredential'
                  : 'translateLlmCredential',
            ),
          ),
        ),
        body: settingsNarrowBody(
          ListView(
            padding: const EdgeInsets.only(
              top: FuncSpacing.sm,
              bottom: FuncSpacing.xl,
            ),
            children: [
              // A form is one card: its fields, then its save at the end
              // (THEME-13).
              SettingsGroup(
                children: [
                  SettingsGroupContent(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: FuncSpacing.sm),
                        ..._fields(),
                        Reveal(
                          child: switch (_status) {
                            final status? => _StatusLine(
                              text: status,
                              isError: _statusIsError,
                            ),
                            null => null,
                          },
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: ParfaitButton.primary(
                            onPressed: _busy ? null : _save,
                            padding: const EdgeInsets.symmetric(
                              horizontal: FuncSpacing.lg,
                              vertical: FuncSpacing.md,
                            ),
                            minSize: const Size(0, 44),
                            icon: _busy && !_clearing ? null : AppIcons.save,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_busy && !_clearing) ...[
                                  const _BusyIndicator(),
                                  const SizedBox(width: FuncSpacing.sm),
                                ],
                                Flexible(
                                  child: Text(
                                    context.l10n.translateCredentialsSave,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              // Clearing is its own row, like a page's restore-defaults.
              SettingsGroup(
                children: [
                  SettingsActionTile(
                    icon: AppIcons.trash,
                    title: Text(context.l10n.translateCredentialsClear),
                    trailing: _busy && _clearing
                        ? const _BusyIndicator()
                        : null,
                    enabled: !_busy,
                    onTap: _clear,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _fields() => [
    if (widget.baidu)
      _credentialField(
        controller: _appIdController,
        label: context.l10n.translateBaiduAppId,
        obscure: false,
      )
    else
      _credentialField(
        controller: _baseUrlController,
        label: context.l10n.translateLlmBaseUrl,
        obscure: false,
        hint: 'https://api.example.com/v1',
      ),
    if (widget.baidu)
      _credentialField(
        controller: _secretController,
        label: context.l10n.translateBaiduSecret,
        obscure: true,
      )
    else
      _credentialField(
        controller: _apiKeyController,
        label: context.l10n.translateLlmApiKey,
        obscure: true,
      ),
    if (!widget.baidu)
      _credentialField(
        controller: _modelController,
        label: context.l10n.translateLlmModel,
        // Under the field, not in the label: a long label is cut at
        // narrow widths.
        helper: context.l10n.translateLlmModelOptional,
        obscure: false,
      ),
  ];

  Widget _credentialField({
    required TextEditingController controller,
    required String label,
    required bool obscure,
    String? hint,
    String? helper,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: FuncSpacing.md),
      child: ParfaitTextField(
        controller: controller,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        labelText: label,
        hintText: hint,
        helperText: helper,
      ),
    );
  }
}

/// The outcome of the last save or clear, over the save button. THEME-08:
/// the status colour is the icon's; the text stays neutral.
class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.text, required this.isError});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: FuncSpacing.md),
      child: Row(
        children: [
          Icon(
            isError ? UiIcons.errorOutline : UiIcons.checkCircle,
            size: 18,
            color: isError ? colors.danger : colors.accentGraphic,
          ),
          const SizedBox(width: FuncSpacing.sm),
          Expanded(
            child: Text(text, style: TextStyle(color: colors.textSecondary)),
          ),
        ],
      ),
    );
  }
}

/// The spinner a busy credentials action shows in its icon's place.
class _BusyIndicator extends StatelessWidget {
  const _BusyIndicator();

  @override
  Widget build(BuildContext context) =>
      const AppSpinner(size: 16, strokeWidth: 2);
}
