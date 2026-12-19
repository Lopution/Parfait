import 'dart:async';

import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/reveal.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/confirm_dialog.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../core/translation/translation_credentials.dart';
import '../../../core/translation/translation_service.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

class TranslationCredentialsPage extends ConsumerStatefulWidget {
  const TranslationCredentialsPage({super.key, required this.baidu});

  final bool baidu;

  @override
  ConsumerState<TranslationCredentialsPage> createState() =>
      _TranslationCredentialsPageState();
}

class _TranslationCredentialsPageState
    extends ConsumerState<TranslationCredentialsPage>
    with SettingsBusyMixin {
  late List<TextEditingController> _controllers;
  late List<FocusNode> _focusNodes;
  late List<String?> _fieldErrors;
  final List<ChangeNotifier> _retiring = [];
  bool _obscureSecret = true;

  /// Bumped by every save and clear: a read that started before one is
  /// older than the store and must not fill the form.
  int _writes = 0;
  String? _status;
  bool _statusIsError = false;

  /// Pristine snapshot of what the secure store last committed (or the
  /// empty form). While a controller diverges the page is dirty and
  /// leaving asks to discard the draft instead of dropping it silently.
  late List<String> _pristine;

  List<String> _snapshot() => [for (final c in _controllers) c.text];

  bool get _dirty {
    for (var i = 0; i < _controllers.length; i++) {
      if (_controllers[i].text != _pristine[i]) return true;
    }
    return false;
  }

  void _onFieldChanged() => setState(() {});

  void _initFields() {
    _controllers = List.generate(
      widget.baidu ? 2 : 3,
      (_) => TextEditingController()..addListener(_onFieldChanged),
    );
    _focusNodes = List.generate(_controllers.length, (_) => FocusNode());
    _fieldErrors = List.filled(_controllers.length, null);
    _pristine = List.filled(_controllers.length, '');
  }

  void _flushRetiring() {
    for (final notifier in _retiring) {
      notifier.dispose();
    }
    _retiring.clear();
  }

  @override
  void initState() {
    super.initState();
    _initFields();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant TranslationCredentialsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.baidu == widget.baidu) return;
    // Wait until after the frame so mounted TextFields detach before disposal.
    for (final controller in _controllers) {
      controller.removeListener(_onFieldChanged);
    }
    _retiring
      ..addAll(_controllers)
      ..addAll(_focusNodes);
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushRetiring());
    _initFields();
    _obscureSecret = true;
    _writes++;
    _status = null;
    _statusIsError = false;
    unawaited(_load());
  }

  @override
  void dispose() {
    _retiring
      ..addAll(_controllers)
      ..addAll(_focusNodes);
    _flushRetiring();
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

  bool _validateFields() {
    final l10n = context.l10n;
    final errors = List<String?>.filled(_controllers.length, null);
    final first = _controllers[0].text.trim();
    final secret = _controllers[1].text.trim();
    if (widget.baidu) {
      if (first.isEmpty) errors[0] = l10n.translateCredentialsInvalid;
    } else {
      final uri = Uri.tryParse(first);
      if (first.isEmpty ||
          uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty) {
        errors[0] = l10n.translateCredentialsInvalid;
      }
    }
    if (secret.isEmpty) errors[1] = l10n.translateCredentialsInvalid;
    final invalid = errors.any((e) => e != null);
    setState(() {
      for (var i = 0; i < errors.length; i++) {
        _fieldErrors[i] = errors[i];
      }
      _status = invalid ? l10n.translateCredentialsInvalid : null;
      _statusIsError = invalid;
    });
    if (invalid) {
      focusFirstFormError(context, [
        for (var i = 0; i < _focusNodes.length; i++)
          (key: null, focusNode: _focusNodes[i], error: errors[i]),
      ]);
    }
    return !invalid;
  }

  Future<void> _save() async {
    if (isBusy || !_validateFields()) return;
    await runBusy(tag: #save, () async {
      // What is written: typing during the write is a new draft.
      final submitted = _snapshot();
      try {
        final store = ref.read(translationCredentialStoreProvider);
        final first = _controllers[0].text.trim();
        final secret = _controllers[1].text.trim();
        _writes++;
        if (widget.baidu) {
          await store.writeBaidu(
            BaiduTranslationCredentials(appId: first, secret: secret),
          );
        } else {
          final model = _controllers[2].text.trim();
          await store.writeLlm(
            LlmTranslationCredentials(
              baseUrl: first,
              apiKey: secret,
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
      }
    });
  }

  Future<void> _clear() => runBusy(tag: #confirm, () async {
    // Destructive-lite: the stored secret is gone for good and must be
    // re-entered before translation works again, so it asks first.
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.translateCredentialsClear,
      content: context.l10n.translateCredentialsClearConfirm,
      confirmLabel: context.l10n.translateCredentialsClear,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    _writes++;
    setBusyTag(#clear);
    setState(() {
      _status = null;
      _statusIsError = false;
    });
    try {
      final store = ref.read(translationCredentialStoreProvider);
      await (widget.baidu ? store.deleteBaidu() : store.deleteLlm());
      ref.read(translationCredentialsRevisionProvider.notifier).bump();
      if (mounted) {
        // The stored row is gone, so the form must not keep showing the
        // deleted values as if they were still configured.
        for (final c in _controllers) {
          c.clear();
        }
        setState(() {
          _fieldErrors.fillRange(0, _fieldErrors.length, null);
          _pristine = _snapshot();
          _status = context.l10n.translateCredentialsCleared;
          _statusIsError = false;
        });
      }
    } on Object {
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
    }
  });

  @override
  Widget build(BuildContext context) => SettingsPageScaffold(
    dirty: _dirty,
    title: settingsText(
      context,
      widget.baidu ? 'translateBaiduCredential' : 'translateLlmCredential',
    ),
    children: [
      // A form is one card: its fields, then its save at the end (THEME-13).
      SettingsGroup(
        children: [
          SettingsGroupContent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: ParfaitSpacing.sm),
                ..._fields(context),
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
                    loading: isBusyWith(#save),
                    onPressed: isBusy ? null : _save,
                    minSize: const Size(0, 44),
                    icon: AppIcons.save,
                    child: Text(
                      context.l10n.translateCredentialsSave,
                      textAlign: TextAlign.center,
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
            trailing: isBusyWith(#clear) ? const SettingsRowSpinner() : null,
            enabled: !isBusy,
            destructive: true,
            onTap: _clear,
          ),
        ],
      ),
    ],
  );

  List<Widget> _fields(BuildContext context) {
    final l10n = context.l10n;
    final specs = widget.baidu
        ? [
            (l10n.translateBaiduAppId, null, null),
            (l10n.translateBaiduSecret, null, null),
          ]
        : [
            (l10n.translateLlmBaseUrl, 'https://api.example.com/v1', null),
            (l10n.translateLlmApiKey, null, null),
            // Under the field, not in the label: a long label is cut at narrow widths.
            (l10n.translateLlmModel, null, l10n.translateLlmModelOptional),
          ];
    return [
      for (final (index, (label, hint, helper)) in specs.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
          child: ParfaitTextField(
            controller: _controllers[index],
            focusNode: _focusNodes[index],
            obscureText: index == 1 && _obscureSecret,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: !widget.baidu && index == 0
                ? TextInputType.url
                : null,
            textInputAction: index + 1 < specs.length
                ? TextInputAction.next
                : TextInputAction.done,
            labelText: label,
            hintText: hint,
            helperText: helper,
            errorText: _fieldErrors[index],
            suffix: index == 1
                ? ParfaitButton.iconCircle(
                    icon: _obscureSecret ? AppIcons.eye : AppIcons.eyeOff,
                    tooltip: _obscureSecret ? l10n.secretShow : l10n.secretHide,
                    onPressed: () =>
                        setState(() => _obscureSecret = !_obscureSecret),
                  )
                : null,
            onChanged: (_) {
              if (_fieldErrors[index] != null) {
                setState(() => _fieldErrors[index] = null);
              }
            },
            onSubmitted: (_) => index + 1 < _focusNodes.length
                ? _focusNodes[index + 1].requestFocus()
                : unawaited(_save()),
          ),
        ),
    ];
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
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
        child: Row(
          children: [
            Icon(
              isError ? UiIcons.errorOutline : UiIcons.checkCircle,
              size: 18,
              color: isError ? colors.danger : colors.accentGraphic,
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            Expanded(
              child: Text(text, style: TextStyle(color: colors.textSecondary)),
            ),
          ],
        ),
      ),
    );
  }
}
