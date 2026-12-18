import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/motion/app_overlays.dart';
import '../../../app/motion/reveal.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/updater/update_service.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';

/// Localized summary label for the currently active update source.
String updateSourceLabel(
  BuildContext context,
  String source, {
  String? resolvedAutoSource,
}) {
  final l10n = context.l10n;
  if (source == UpdateMirror.autoValue) {
    if (resolvedAutoSource == null) return l10n.aboutUpdateSourceAuto;
    final active = resolvedAutoSource == UpdateMirror.directValue
        ? l10n.aboutUpdateSourceDirect
        : UpdateMirror.displayHost(resolvedAutoSource);
    return l10n.aboutUpdateSourceAutoActive(active);
  }
  if (source == UpdateMirror.directValue) {
    return l10n.aboutUpdateSourceDirect;
  }
  return UpdateMirror.displayHost(source);
}

/// Opens the update-source picker with one-tap parallel latency probing and a
/// custom HTTPS mirror prefix input.
Future<void> showUpdateSourceDialog(
  BuildContext context, {
  required UpdateService service,
}) => showAppDialog<void>(
  context: context,
  builder: (_) => _AboutUpdateSourceDialog(service: service),
);

class _AboutUpdateSourceDialog extends ConsumerStatefulWidget {
  const _AboutUpdateSourceDialog({required this.service});

  final UpdateService service;

  @override
  ConsumerState<_AboutUpdateSourceDialog> createState() =>
      _AboutUpdateSourceDialogState();
}

class _AboutUpdateSourceDialogState
    extends ConsumerState<_AboutUpdateSourceDialog>
    with SettingsBusyMixin {
  late final TextEditingController _customController;
  late final FocusNode _customFocusNode;
  final Map<String, UpdateSourceProbeResult> _probeResults = {};
  final Set<String> _probingTargets = {};
  var _probeGeneration = 0;
  var _probing = false;
  var _customDirty = false;
  var _showCustomEditor = false;
  String? _customError;

  @override
  void initState() {
    super.initState();
    final savedCustom = ref.read(customUpdateSourceProvider) ?? '';
    _customController = TextEditingController(text: savedCustom);
    _customFocusNode = FocusNode();
    _showCustomEditor = UpdateMirror.isCustomSetting(
      ref.read(updateSourceProvider),
    );
  }

  @override
  void dispose() {
    _probeGeneration++;
    _customController.dispose();
    _customFocusNode.dispose();
    super.dispose();
  }

  Future<void> _select(String source, {bool close = true}) => runBusy(() async {
    final saved = await persistSettings(
      context,
      () => ref.read(settingsProvider.notifier).selectUpdateSource(source),
    );
    if (close && saved && mounted) Navigator.pop(context);
  });

  Future<void> _saveCustom() async {
    if (isBusy) return;
    final normalized = UpdateMirror.normalizePrefix(_customController.text);
    if (normalized == null) {
      final message = context.l10n.aboutUpdateSourceCustomInvalid;
      setState(() => _customError = message);
      reportFieldError(context, _customFocusNode, message);
      return;
    }
    setState(() => _customError = null);
    await runBusy(tag: #saveCustom, () async {
      final saved = await persistSettings(
        context,
        () =>
            ref.read(settingsProvider.notifier).selectUpdateSource(normalized),
      );
      if (!saved || !mounted) return;
      final editedDuringSave =
          UpdateMirror.normalizePrefix(_customController.text) != normalized;
      if (editedDuringSave) {
        setState(() => _customDirty = true);
        showAppSnackBar(context, context.l10n.saved);
        return;
      }
      _customDirty = false;
      showAppSnackBar(context, context.l10n.saved);
      Navigator.pop(context);
    });
  }

  Future<void> _runProbe() async {
    final generation = ++_probeGeneration;
    final draftCustom = UpdateMirror.normalizePrefix(_customController.text);
    final savedCustom = ref.read(customUpdateSourceProvider);
    final customTarget = draftCustom ?? savedCustom;
    final targets = <String>[
      UpdateMirror.directValue,
      ...UpdateMirror.builtInPrefixes,
      if (customTarget != null && !UpdateMirror.isBuiltInPrefix(customTarget))
        customTarget,
    ];
    setState(() {
      _probing = true;
      _probeResults.clear();
      _probingTargets
        ..clear()
        ..addAll(targets);
    });
    await Future.wait([
      for (final target in targets)
        widget.service.probeSource(target).then((result) {
          if (!mounted || generation != _probeGeneration) return;
          setState(() {
            _probeResults[target] = result;
            _probingTargets.remove(target);
          });
        }),
    ]);
    if (!mounted || generation != _probeGeneration) return;
    setState(() => _probing = false);
  }

  Widget? _probeStatusSubtitle(BuildContext context, String target) {
    final colors = ParfaitTheme.of(context).colors;
    if (_probingTargets.contains(target)) {
      return Text(context.l10n.aboutUpdateSourceTesting);
    }
    final result = _probeResults[target];
    if (result == null) return null;
    if (result.reachable && result.latencyMs != null) {
      return Text(
        context.l10n.aboutUpdateSourceReachable(result.latencyMs!),
        style: TextStyle(
          color: colors.accentText,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }
    return Text(
      context.l10n.aboutUpdateSourceUnreachable,
      style: TextStyle(color: colors.danger),
    );
  }

  Widget _customSubtitle(BuildContext context, String? savedCustom) {
    final l10n = context.l10n;
    final draftCustom = UpdateMirror.normalizePrefix(_customController.text);
    final probeTarget = draftCustom ?? savedCustom;
    final hostLabel = savedCustom == null
        ? l10n.aboutUpdateSourceCustomUnset
        : UpdateMirror.displayHost(savedCustom);
    if (probeTarget == null) return Text(hostLabel);
    final probe = _probeStatusSubtitle(context, probeTarget);
    if (probe == null) return Text(hostLabel);
    return Row(
      children: [
        Flexible(child: Text(hostLabel, overflow: TextOverflow.ellipsis)),
        const Text(' · '),
        probe,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final l10n = context.l10n;
    final activeSource = ref.watch(updateSourceProvider);
    final savedCustom = ref.watch(customUpdateSourceProvider);
    if (!_customDirty &&
        savedCustom != null &&
        _customController.text != savedCustom) {
      _customController.text = savedCustom;
    }
    final isCustom = UpdateMirror.isCustomSetting(activeSource);
    return PopScope(
      canPop: !isBusy,
      child: ParfaitDialog(
        title: Row(
          children: [
            Expanded(child: Text(l10n.aboutUpdateSource)),
            ParfaitButton.quiet(
              compact: true,
              loading: _probing,
              onPressed: isBusy ? null : _runProbe,
              icon: AppIcons.network,
              child: Text(l10n.aboutUpdateSourceTest),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.aboutUpdateSourceNotice,
              style: theme.typography.bodySmall.copyWith(
                color: theme.colors.textSecondary,
              ),
            ),
            const SizedBox(height: ParfaitSpacing.sm),
            SettingsChoiceTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.aboutUpdateSourceAuto),
              subtitle: Text(l10n.aboutUpdateSourceAutoHint),
              selected: activeSource == UpdateMirror.autoValue,
              onTap: isBusy
                  ? null
                  : () => unawaited(_select(UpdateMirror.autoValue)),
            ),
            SettingsChoiceTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.aboutUpdateSourceDirect),
              subtitle: _probeStatusSubtitle(context, UpdateMirror.directValue),
              selected: activeSource == UpdateMirror.directValue,
              onTap: isBusy
                  ? null
                  : () => unawaited(_select(UpdateMirror.directValue)),
            ),
            for (final prefix in UpdateMirror.builtInPrefixes)
              SettingsChoiceTile(
                contentPadding: EdgeInsets.zero,
                title: Text(UpdateMirror.displayHost(prefix)),
                subtitle: _probeStatusSubtitle(context, prefix),
                selected: activeSource == prefix,
                onTap: isBusy ? null : () => unawaited(_select(prefix)),
              ),
            SettingsChoiceTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.aboutUpdateSourceCustom),
              subtitle: _customSubtitle(context, savedCustom),
              selected: isCustom,
              onTap: isBusy
                  ? null
                  : () {
                      setState(() => _showCustomEditor = true);
                      if (savedCustom != null && !isCustom) {
                        unawaited(_select(savedCustom, close: false));
                      } else {
                        _customFocusNode.requestFocus();
                      }
                    },
            ),
            Reveal(
              child: _showCustomEditor || isCustom
                  ? Padding(
                      padding: const EdgeInsets.only(top: ParfaitSpacing.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ParfaitTextField(
                            controller: _customController,
                            focusNode: _customFocusNode,
                            keyboardType: TextInputType.url,
                            labelText: l10n.aboutUpdateSourceCustom,
                            helperText: l10n.aboutUpdateSourceCustomHint,
                            errorText: _customError,
                            onChanged: (_) => setState(() {
                              _customDirty = true;
                              if (_customError != null) _customError = null;
                            }),
                            onSubmitted: (_) => unawaited(_saveCustom()),
                          ),
                          const SizedBox(height: ParfaitSpacing.sm),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: ParfaitButton.primary(
                              loading: isBusyWith(#saveCustom),
                              onPressed: isBusy ? null : _saveCustom,
                              child: Text(l10n.save),
                            ),
                          ),
                        ],
                      ),
                    )
                  : null,
            ),
          ],
        ),
        actions: [
          ParfaitButton.quiet(
            onPressed: isBusy ? null : () => Navigator.pop(context),
            child: Text(context.l10n.closeButtonTooltip),
          ),
        ],
      ),
    );
  }
}
