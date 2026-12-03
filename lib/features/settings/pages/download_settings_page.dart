import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_choice_tile.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../core/download/caption_exporter.dart';
import '../../../core/download/naming_rule.dart';
import '../../../core/platform/platform_caps.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/settings/settings_enums.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';
import '../../../app/widgets/app_slider.dart';
import '../settings_catalog.dart';
import '../../../app/layout/content_widths.dart';

/// Template variables in the order the chips list them: the work, its
/// pages, the file, dates, then the series. Covers
/// [NamingRule.supportedVariables].
const List<String> _variableOrder = [
  'artist',
  'title',
  'id',
  'author_id',
  'page',
  'page1',
  'pages',
  'ext',
  'w',
  'h',
  'date',
  'created',
  'series',
  'series_order',
  'chapters',
];

String _variableLabel(AppLocalizations l10n, String name) => switch (name) {
  'artist' => l10n.namingVarArtist,
  'title' => l10n.namingVarTitle,
  'id' => l10n.namingVarId,
  'author_id' => l10n.namingVarAuthorId,
  'page' => l10n.namingVarPage,
  'page1' => l10n.namingVarPage1,
  'pages' => l10n.namingVarPages,
  'ext' => l10n.namingVarExt,
  'w' => l10n.namingVarW,
  'h' => l10n.namingVarH,
  'date' => l10n.namingVarDate,
  'created' => l10n.namingVarCreated,
  'series' => l10n.namingVarSeries,
  'series_order' => l10n.namingVarSeriesOrder,
  'chapters' => l10n.namingVarChapters,
  _ => throw ArgumentError.value(name, 'name', 'not a template variable'),
};

class DownloadSettingsPage extends ConsumerStatefulWidget {
  const DownloadSettingsPage({super.key});

  @override
  ConsumerState<DownloadSettingsPage> createState() =>
      _DownloadSettingsPageState();
}

class _DownloadSettingsPageState extends ConsumerState<DownloadSettingsPage> {
  static const int _templateMaxLength = 128;

  late final TextEditingController _templateController;
  late final FocusNode _templateFocusNode;
  int? _draftMaxDownloads;
  bool _templateDirty = false;

  @override
  void initState() {
    super.initState();
    _templateController = TextEditingController();
    _templateFocusNode = FocusNode();
  }

  @override
  void dispose() {
    _templateController.dispose();
    _templateFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(settingsProvider);
    final settings = state.value;
    if (settings == null) {
      return settingsUnavailable(
        context,
        ref,
        state,
        titleKey: 'downloadSettings',
      );
    }
    _draftMaxDownloads ??= settings.maxDownloadCount;
    final namingRule = settings.namingRule;
    // The sync respects the draft: an uncommitted edit survives unrelated
    // rebuilds (slider preview, preset taps) until Save commits or the
    // leave-guard drops it.
    if (!_templateDirty &&
        _templateController.text != (namingRule.template ?? '')) {
      _templateController.text = namingRule.template ?? '';
    }
    final destination = settings.downloadDestination;
    final platform = Theme.of(context).platform;
    final caps = ref.watch(platformCapsProvider);
    final captionFitsHere = captionFits(
      destination,
      isAndroid: caps.supportsMediaStore,
      isIOS: caps.supportsPhotoLibrary,
    );
    final showSubfolders =
        Setting.downloadSubfolderMode.available &&
        platform != TargetPlatform.iOS;
    final paperSurface = settingsPageSurface(context);
    return guardDraft(
      dirty: _templateDirty,
      child: Scaffold(
        backgroundColor: paperSurface,
        appBar: AppTopBar(
          backgroundColor: paperSurface,
          contentWidth: ContentWidths.settings,
          title: Text(context.l10n.downloadSettings),
        ),
        body: settingsNarrowBody(
          ListView(
            padding: const EdgeInsets.only(
              top: FuncSpacing.sm,
              bottom: FuncSpacing.xl,
            ),
            children: [
              SettingsGroup(
                title: Text(context.l10n.downloadGroupTasks),
                children: [
                  // One row: the label names the slider under it.
                  SettingsGroupContent(
                    setting: Setting.maxDownloadCount,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          context.l10n.labelValue(
                            context.l10n.maxDownloadCount,
                            '$_draftMaxDownloads',
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        // immediate-with-preview (D2): the thumb previews
                        // `_draftMaxDownloads`, the write commits on release
                        // and a failure rolls the draft back to the
                        // persisted count.
                        AppSlider(
                          min: 1,
                          max: 10,
                          divisions: 9,
                          value:
                              (_draftMaxDownloads ?? settings.maxDownloadCount)
                                  .toDouble(),
                          label: '$_draftMaxDownloads',
                          onChanged: (value) => setState(
                            () => _draftMaxDownloads = value.round(),
                          ),
                          onChangeEnd: (value) =>
                              _saveMaxDownloads(value.round()),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              SettingsGroup(
                title: Text(context.l10n.downloadGroupImages),
                children: [
                  SettingsTile(
                    setting: SettingsPageRef.downloadDestination,
                    subtitle: Text(
                      downloadDestinationLabel(context, destination),
                    ),
                    onTap: () => openSettingsPage(
                      context,
                      '/settings/download/destination',
                    ),
                  ),
                  SettingsControl(
                    setting: Setting.downloadCaption,
                    subtitle: Text(
                      captionFitsHere
                          ? context.l10n.downloadCaptionHint
                          : context.l10n.downloadCaptionAlbumUnsupported,
                    ),
                    value: settings.downloadCaption && captionFitsHere,
                    onChanged: captionFitsHere
                        ? (enabled) => persistSettings(
                            context,
                            () => ref
                                .read(settingsProvider.notifier)
                                .setDownloadCaption(enabled),
                          )
                        : null,
                  ),
                  if (showSubfolders) ...[
                    SettingsMenuTile<DownloadSubfolderMode>(
                      setting: Setting.downloadSubfolderMode,
                      value: settings.downloadSubfolderMode,
                      options: [
                        for (final mode in DownloadSubfolderMode.values)
                          AppMenuEntry(
                            value: mode,
                            label: downloadSubfolderModeLabel(context, mode),
                          ),
                      ],
                      onChanged: (mode) => persistSettings(
                        context,
                        () => ref
                            .read(settingsProvider.notifier)
                            .setDownloadSubfolderMode(mode),
                      ),
                    ),
                    SettingsControl(
                      setting: Setting.downloadMultiPageSubfolder,
                      subtitle: Text(
                        context.l10n.downloadMultiPageSubfolderHint,
                      ),
                      value: settings.downloadMultiPageSubfolder,
                      onChanged: (enabled) => persistSettings(
                        context,
                        () => ref
                            .read(settingsProvider.notifier)
                            .setDownloadMultiPageSubfolder(enabled),
                      ),
                    ),
                  ],
                  SettingsControl(
                    setting: Setting.downloadPadPageNumbers,
                    subtitle: Text(context.l10n.downloadPadPageNumbersHint),
                    value: settings.downloadPadPageNumbers,
                    onChanged: (enabled) => persistSettings(
                      context,
                      () => ref
                          .read(settingsProvider.notifier)
                          .setDownloadPadPageNumbers(enabled),
                    ),
                  ),
                ],
              ),
              if (SettingsPageRef.novelExportDestination.available &&
                  platform != TargetPlatform.iOS)
                SettingsGroup(
                  title: Text(context.l10n.downloadGroupNovels),
                  children: [
                    SettingsTile(
                      setting: SettingsPageRef.novelExportDestination,
                      subtitle: Text(
                        novelExportDestinationLabel(
                          context,
                          globalDestination: destination,
                          novelSafTreeUri: settings.novelExportSafTreeUri,
                        ),
                      ),
                      onTap: () => openSettingsPage(
                        context,
                        '/settings/download/novel-destination',
                      ),
                    ),
                  ],
                ),
              SettingsGroup(
                setting: Setting.namingPreset,
                title: Text(context.l10n.namingPreset),
                children: [
                  for (final preset in NamingPreset.values)
                    SettingsChoiceTile(
                      title: Text(namingPresetLabel(context, preset)),
                      selected: namingRule.preset == preset,
                      onTap: () => _selectNamingPreset(namingRule, preset),
                    ),
                  if (namingRule.preset == NamingPreset.custom)
                    // The template, its helpers and its save are one row.
                    SettingsGroupContent(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _templateController,
                            focusNode: _templateFocusNode,
                            decoration: InputDecoration(
                              labelText: context.l10n.namingTemplate,
                              // The hint is the template syntax itself: the
                              // parameterized getter can't go through the
                              // key-based `settingsText` lookup (it would
                              // return the raw key).
                              hintText: context.l10n.namingTemplateHint(
                                '{artist}',
                                '{title}',
                                '{id}',
                                '{page}',
                                '{ext}',
                              ),
                              // One unbroken token: on narrow screens with
                              // large text it needs a second line.
                              hintMaxLines: 2,
                              errorText:
                                  !NamingRule.isValidTemplate(
                                    _templateController.text,
                                  )
                                  ? context.l10n.namingTemplateInvalid
                                  : null,
                            ),
                            maxLength: _templateMaxLength,
                            onChanged: (_) =>
                                setState(() => _templateDirty = true),
                          ),
                          _variableChips(context),
                          const SizedBox(height: FuncSpacing.sm),
                          Text(
                            context.l10n.labelValue(
                              context.l10n.namingPreview,
                              _previewName(
                                context,
                                NamingRule(
                                  preset: NamingPreset.custom,
                                  template: _templateController.text,
                                ),
                                padPageNumbers: settings.downloadPadPageNumbers,
                              ),
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          // An invalid template disables the action instead
                          // of silently no-op'ing — the errorText already
                          // explains why.
                          Align(
                            alignment: Alignment.centerRight,
                            child: FilledButton(
                              onPressed:
                                  NamingRule.isValidTemplate(
                                    _templateController.text,
                                  )
                                  ? _saveTemplate
                                  : null,
                              child: Text(context.l10n.save),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One chip per variable, labelled with what it inserts. The region
  /// counts as part of the field, so a tap keeps the cursor where it was.
  Widget _variableChips(BuildContext context) {
    final l10n = context.l10n;
    return TextFieldTapRegion(
      child: Wrap(
        spacing: FuncSpacing.sm,
        runSpacing: FuncSpacing.sm,
        children: [
          for (final name in _variableOrder)
            ActionChip(
              label: Text(
                _variableLabel(l10n, name),
                semanticsLabel: '${_variableLabel(l10n, name)}, {$name}',
              ),
              onPressed: () => _insertVariable(name),
            ),
        ],
      ),
    );
  }

  /// Puts `{name}` at the cursor, replacing a selection; with no cursor
  /// yet it goes at the end. A variable that would push the template past
  /// the field's limit is not inserted — counted in characters, as the
  /// field's own counter does. Code edits don't fire `onChanged`, so the
  /// draft flag and the preview are refreshed here.
  void _insertVariable(String name) {
    final token = '{$name}';
    final value = _templateController.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(selection.start, selection.end, token);
    if (text.characters.length > _templateMaxLength) return;
    _templateController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: selection.start + token.length,
      ),
    );
    _templateFocusNode.requestFocus();
    setState(() => _templateDirty = true);
  }

  /// Every variable has a sample, so any chip visibly changes the preview.
  String _previewName(
    BuildContext context,
    NamingRule rule, {
    bool padPageNumbers = false,
  }) {
    final l10n = context.l10n;
    return rule.preview(
      illustId: 123456,
      pageIndex: 0,
      extension: 'jpg',
      artist: l10n.namingSampleArtist,
      title: l10n.namingSampleTitle,
      date: DateTime(2026, 9, 1, 12, 30),
      authorId: 7890,
      totalPages: 12,
      width: 1200,
      height: 1600,
      seriesTitle: l10n.namingSampleSeries,
      seriesOrder: 2,
      seriesTotal: 10,
      padPageNumbers: padPageNumbers,
    );
  }

  Future<void> _selectNamingPreset(
    NamingRule current,
    NamingPreset next,
  ) async {
    if (current.preset == next) return;
    final saved = await persistSettings(
      context,
      () => ref
          .read(settingsProvider.notifier)
          .setNamingRule(NamingRule(preset: next)),
    );
    if (saved && mounted && next != NamingPreset.custom && _templateDirty) {
      setState(() => _templateDirty = false);
    }
  }

  Future<void> _saveTemplate() async {
    final template = _templateController.text.trim();
    if (!NamingRule.isValidTemplate(template)) return;
    final saved = await persistSettings(
      context,
      () => ref
          .read(settingsProvider.notifier)
          .setNamingRule(
            NamingRule(preset: NamingPreset.custom, template: template),
          ),
    );
    if (saved && mounted) {
      // Edited during the write: a newer draft.
      setState(
        () => _templateDirty = _templateController.text.trim() != template,
      );
      showAppSnackBar(context, context.l10n.saved);
    }
  }

  Future<void> _saveMaxDownloads(int value) async {
    final previous = _draftMaxDownloads;
    final saved = await persistSettings(
      context,
      () => ref.read(settingsProvider.notifier).setMaxDownloadCount(value),
    );
    if (!saved && mounted) {
      final committed = ref.read(settingsProvider).value?.maxDownloadCount;
      setState(() => _draftMaxDownloads = committed ?? previous);
    }
  }
}
