import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/clipboard.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/reveal.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../app/widgets/confirm_dialog.dart';
import '../../../app/widgets/edge_icon_buttons.dart';
import '../../../app/widgets/settings/settings_action_tile.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../core/logging/crash_log.dart';
import '../../../core/platform/app_storage_paths.dart';
import '../../../core/platform/platform_caps.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/share/share_service.dart';
import '../../../core/updater/update_manifest.dart';
import '../../../core/updater/update_providers.dart';
import '../../../core/updater/update_service.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';
import 'about_licenses_page.dart';
import 'about_update_source_dialog.dart';

export 'about_licenses_page.dart' show LicensesSettingsPage;

SettingsGroup _updateStatusGroup(
  BuildContext context, {
  required IconData icon,
  required String subtitle,
}) => SettingsGroup(
  setting: Setting.aboutCheckUpdate,
  children: [
    SettingsActionTile(
      icon: icon,
      title: Text(context.l10n.aboutCheckUpdate),
      subtitle: Text(subtitle),
    ),
  ],
);

class AboutSettingsPage extends ConsumerStatefulWidget {
  const AboutSettingsPage({super.key});

  @override
  ConsumerState<AboutSettingsPage> createState() => _AboutSettingsPageState();
}

class _AboutSettingsPageState extends ConsumerState<AboutSettingsPage> {
  static const _sourceRepositoryUrl = 'https://github.com/$updateRepository';

  /// Version comes from the platform package, not a literal: the pubspec
  /// `version:` line is the single source of truth. The build number is
  /// left out: it is the versionCode with the split APK's ABI offset (2001
  /// for arm64 0.9.0), which means nothing to a reader.
  late final Future<PackageInfo> _packageInfo = PackageInfo.fromPlatform();
  late final Future<DisplayMode?> _activeDisplayMode = _readActiveDisplayMode();

  static Future<DisplayMode?> _readActiveDisplayMode() async {
    try {
      return await FlutterDisplayMode.active;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Fire-and-forget like the spotlight outbound links: the browser owns
  /// the failure surface when no handler can open the URL.
  void _openSourceRepository() {
    unawaited(
      launchUrl(
        Uri.parse(_sourceRepositoryUrl),
        mode: LaunchMode.externalApplication,
      ),
    );
  }

  Future<void> _copySourceUrl() => copyToClipboard(
    context,
    _sourceRepositoryUrl,
    message: context.l10n.linkCopied,
  );

  @override
  Widget build(BuildContext context) {
    final updateService = ref.watch(updateServiceProvider);
    return SettingsPageScaffold(
      title: context.l10n.aboutSettings,
      children: [
        // Facts about the app, not rows: no card, nothing to press.
        AboutAppHeader(
          name: 'Parfait',
          attribution: Text(context.l10n.aboutAttributionText),
        ),
        SettingsGroup(
          children: [
            FutureBuilder<PackageInfo>(
              future: _packageInfo,
              builder: (context, snapshot) => SettingsActionTile(
                icon: AppIcons.info,
                setting: Setting.aboutVersion,
                trailing: Text(snapshot.data?.version ?? '—'),
              ),
            ),
            SettingsTile(
              icon: AppIcons.localNovel,
              setting: Setting.aboutLicense,
              subtitle: Text(context.l10n.aboutLicenseText),
              onTap: () =>
                  openSettingsPage(context, '/settings/about/licenses'),
            ),
            SettingsActionTile(
              icon: AppIcons.code,
              setting: Setting.aboutSource,
              subtitle: const _ExternalLinkText('github.com/$updateRepository'),
              onTap: _openSourceRepository,
              trailing: EdgeIconButtons(
                children: [
                  ParfaitButton.iconCircle(
                    icon: AppIcons.copy,
                    tooltip: context.l10n.copy,
                    onPressed: _copySourceUrl,
                  ),
                ],
              ),
            ),
            Builder(
              builder: (tileContext) => SettingsActionTile(
                icon: AppIcons.bugReport,
                setting: Setting.aboutExportLogs,
                onTap: () => _exportCrashLog(
                  tileContext,
                  shareService: ref.read(shareServiceProvider),
                  isDesktop: ref.read(platformCapsProvider).isDesktop,
                ),
              ),
            ),
            if (Setting.aboutDisplayRefreshRate.available)
              FutureBuilder<DisplayMode?>(
                future: _activeDisplayMode,
                builder: (context, snapshot) => SettingsActionTile(
                  icon: AppIcons.gauge,
                  setting: Setting.aboutDisplayRefreshRate,
                  trailing: Text(
                    snapshot.data != null
                        ? '${snapshot.data!.refreshRate.toStringAsFixed(0)} Hz'
                        : '—',
                  ),
                ),
              ),
          ],
        ),
        // The self-update block owns its own SettingsGroup so every row
        // receives native grouped dividers and consistent rhythm.
        updateService.when(
          loading: () => _updateStatusGroup(
            context,
            icon: AppIcons.update,
            subtitle: context.l10n.aboutCheckingUpdate,
          ),
          error: (_, _) => _updateStatusGroup(
            context,
            icon: UiIcons.warning,
            subtitle: context.l10n.aboutUpdateUnavailable,
          ),
          data: (service) => _AboutUpdateSection(service: service),
        ),
      ],
    );
  }
}

Future<void> _exportCrashLog(
  BuildContext context, {
  required ShareService shareService,
  required bool isDesktop,
}) async {
  final shareOrigin = shareOriginOf(context);
  final directory = await AppStoragePaths.active.resolveSupportDir();
  final file = CrashLog.fileFor(directory);
  final hasLog = await file.exists() && await file.length() > 0;
  if (!context.mounted) return;
  if (!hasLog) {
    showAppSnackBar(context, context.l10n.aboutNoLogs);
    return;
  }
  if (isDesktop) {
    final location = await getSaveLocation(suggestedName: 'parfait-crash.log');
    if (location == null) return;
    try {
      await File(location.path).writeAsBytes(await file.readAsBytes());
      if (context.mounted) showAppSnackBar(context, context.l10n.saved);
    } on Object {
      if (context.mounted) showAppSnackBar(context, context.l10n.errorStorage);
    }
    return;
  }
  try {
    await shareService.shareFiles(
      [XFile(file.path)],
      subject: 'parfait-crash.log',
      sharePositionOrigin: shareOrigin,
    );
  } on Object {
    if (context.mounted) showAppSnackBar(context, context.l10n.errorUnknown);
  }
}

class _AboutUpdateSection extends ConsumerStatefulWidget {
  const _AboutUpdateSection({required this.service});

  final UpdateService service;

  @override
  ConsumerState<_AboutUpdateSection> createState() =>
      _AboutUpdateSectionState();
}

class _AboutUpdateSectionState extends ConsumerState<_AboutUpdateSection> {
  late Future<UpdateCapability> _capability;
  UpdateCheckResult? _checkResult;
  UpdateApplyResult? _applyResult;
  var _checking = false;
  var _applying = false;

  @override
  void initState() {
    super.initState();
    _capability = widget.service.capability();
    // Restore the service's remembered check and any in-flight download so
    // leaving and returning to About preserves progress and cancellation.
    _syncFromService();
    widget.service.addStatusListener(_onServiceStatusChanged);
  }

  @override
  void didUpdateWidget(covariant _AboutUpdateSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      oldWidget.service.removeStatusListener(_onServiceStatusChanged);
      _capability = widget.service.capability();
      _syncFromService();
      widget.service.addStatusListener(_onServiceStatusChanged);
    }
  }

  @override
  void dispose() {
    widget.service.removeStatusListener(_onServiceStatusChanged);
    super.dispose();
  }

  void _syncFromService() {
    _checkResult = widget.service.lastCheck;
    _applyResult = widget.service.lastApplyResult;
    _checking = widget.service.isChecking;
    _applying = widget.service.isApplying;
  }

  void _onServiceStatusChanged() {
    if (!mounted) return;
    setState(_syncFromService);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<UpdateCapability>(
      future: _capability,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _updateStatusGroup(
            context,
            icon: AppIcons.update,
            subtitle: context.l10n.aboutCheckingUpdate,
          );
        }
        final capability = snapshot.data;
        if (snapshot.hasError || capability == null) {
          return _updateStatusGroup(
            context,
            icon: UiIcons.warning,
            subtitle: context.l10n.aboutUpdateUnavailable,
          );
        }
        if (capability.storeManaged ||
            capability.flavor == UpdateFlavor.fdroid) {
          final android =
              ParfaitTheme.of(context).platform == TargetPlatform.android;
          return _updateStatusGroup(
            context,
            icon: android ? AppIcons.store : UiIcons.warning,
            subtitle: android
                ? context.l10n.aboutUpdateStore
                : context.l10n.aboutUpdateUnavailable,
          );
        }
        if (!capability.enabled) {
          return _updateStatusGroup(
            context,
            icon: UiIcons.warning,
            subtitle: context.l10n.aboutUpdateUnavailable,
          );
        }
        return _githubUpdateControls(context);
      },
    );
  }

  static String? _formatAssetSize(int bytes) {
    if (bytes < 1024) return null;
    final mb = bytes / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(1)} MB';
    return '${(bytes / 1024).round()} KB';
  }

  Widget _githubUpdateControls(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final result = _checkResult;
    final release = result?.release;
    final status = result?.status;
    final statusText = switch (status) {
      UpdateCheckStatus.available => context.l10n.labelValue(
        context.l10n.aboutUpdateAvailable,
        '${release!.manifest.version}',
      ),
      UpdateCheckStatus.disabled => context.l10n.aboutUpdateUnavailable,
      UpdateCheckStatus.noUpdate => context.l10n.aboutUpdateNoUpdate,
      UpdateCheckStatus.prerelease => context.l10n.aboutUpdatePrerelease,
      // Failure states split by the action the user can take (R10): retry
      // after fixing the network, wait out GitHub rate limiting, report an
      // invalid manifest, or just acknowledge a busy/generic failure.
      UpdateCheckStatus.offline => context.l10n.aboutUpdateOffline,
      UpdateCheckStatus.rateLimited => context.l10n.aboutUpdateRateLimited,
      UpdateCheckStatus.invalid => context.l10n.aboutUpdateInvalid,
      UpdateCheckStatus.busy => context.l10n.aboutUpdateBusy,
      UpdateCheckStatus.failed => context.l10n.aboutUpdateFailed,
      null => null,
    };
    final Color? statusColor = switch (status) {
      UpdateCheckStatus.available => colors.accentText,
      UpdateCheckStatus.noUpdate => colors.success,
      UpdateCheckStatus.prerelease || UpdateCheckStatus.busy => colors.warning,
      UpdateCheckStatus.offline ||
      UpdateCheckStatus.rateLimited ||
      UpdateCheckStatus.invalid ||
      UpdateCheckStatus.failed => colors.danger,
      _ => null,
    };
    final applyStatus = _applyResult?.status;
    final applyText = switch (applyStatus) {
      UpdateApplyStatus.installPermissionRequired =>
        context.l10n.aboutUpdatePermission,
      UpdateApplyStatus.installStarted => context.l10n.aboutUpdateStarted,
      UpdateApplyStatus.canceled => context.l10n.aboutUpdateCanceled,
      UpdateApplyStatus.failed => context.l10n.aboutUpdateFailed,
      _ => null,
    };
    final (applyBg, applyFg, applyIcon) = switch (applyStatus) {
      UpdateApplyStatus.installStarted => (
        colors.successSoft,
        colors.success,
        UiIcons.check,
      ),
      UpdateApplyStatus.installPermissionRequired => (
        colors.warningSoft,
        colors.warning,
        UiIcons.warning,
      ),
      UpdateApplyStatus.failed => (
        colors.dangerSoft,
        colors.danger,
        UiIcons.warning,
      ),
      _ => (colors.surfaces.inset, colors.textSecondary, AppIcons.info),
    };
    final updateSource = ref.watch(updateSourceProvider);
    final subtitleText = _checking
        ? context.l10n.aboutCheckingUpdate
        : _applying
        ? context.l10n.aboutUpdateDownloading
        : statusText;
    final Widget trailingAction = _applying
        ? ParfaitButton.tonal(
            compact: true,
            onPressed: _cancelApply,
            icon: UiIcons.close,
            child: Text(context.l10n.cancel),
          )
        : release != null
        ? ParfaitButton.iconCircle(
            icon: UiIcons.refresh,
            tooltip: context.l10n.aboutCheckUpdate,
            onPressed: _checking ? null : _check,
          )
        : ParfaitButton.tonal(
            compact: true,
            onPressed: _checking ? null : _check,
            icon: _checking ? null : UiIcons.refresh,
            child: _checking
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ParfaitSpinner(size: 14, strokeWidth: 2),
                      const SizedBox(width: ParfaitSpacing.xs),
                      Text(context.l10n.aboutCheckUpdate),
                    ],
                  )
                : Text(context.l10n.aboutCheckUpdate),
          );
    final sizeText = release == null
        ? null
        : _formatAssetSize(release.manifest.asset.exactSize);
    final showDownloadPanel = release != null && !_applying && !_checking;

    return SettingsGroup(
      setting: Setting.aboutCheckUpdate,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsActionTile(
              icon: AppIcons.update,
              title: Text(context.l10n.aboutCheckUpdate),
              subtitle: subtitleText == null
                  ? null
                  : Text(
                      subtitleText,
                      style: _checking || _applying || statusColor == null
                          ? null
                          : TextStyle(
                              color: statusColor,
                              fontWeight: status == UpdateCheckStatus.available
                                  ? FontWeight.w600
                                  : null,
                            ),
                    ),
              trailing: trailingAction,
            ),
            _paddedReveal(
              _checking || _applying ? const ParfaitProgressBar() : null,
            ),
            _paddedReveal(
              applyText == null
                  ? null
                  : ParfaitSurface(
                      color: applyBg,
                      borderRadius: ParfaitShape.control,
                      padding: const EdgeInsets.symmetric(
                        horizontal: ParfaitSpacing.md,
                        vertical: ParfaitSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(applyIcon, size: 16, color: applyFg),
                          const SizedBox(width: ParfaitSpacing.sm),
                          Expanded(
                            child: Text(
                              applyText,
                              style: theme.typography.bodySmall.copyWith(
                                color: applyFg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            _paddedReveal(
              !showDownloadPanel
                  ? null
                  : ParfaitSurface(
                      color: colors.accentSoft,
                      borderRadius: ParfaitShape.control,
                      borderSide: BorderSide(color: colors.accentSoftBorder),
                      padding: const EdgeInsets.all(ParfaitSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(
                                AppIcons.update,
                                size: 16,
                                color: colors.accentGraphic,
                              ),
                              const SizedBox(width: ParfaitSpacing.xs),
                              Expanded(
                                child: Text(
                                  'v${release.manifest.version}',
                                  style: theme.typography.titleSmall.copyWith(
                                    color: colors.accentText,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                              if (sizeText != null)
                                Text(
                                  sizeText,
                                  style: theme.typography.labelMedium.copyWith(
                                    color: colors.textSecondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: ParfaitSpacing.sm),
                          ParfaitButton.primary(
                            expand: true,
                            onPressed: () => _confirmAndApply(context, release),
                            icon: AppIcons.download,
                            child: Text(context.l10n.aboutUpdateDownload),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
        SettingsActionTile(
          icon: AppIcons.network,
          title: Text(context.l10n.aboutUpdateSource),
          subtitle: Text(
            updateSourceLabel(
              context,
              updateSource,
              resolvedAutoSource: widget.service.resolvedAutoSource,
            ),
          ),
          trailing: const Icon(UiIcons.chevronRight),
          enabled: !_checking && !_applying,
          onTap: _checking || _applying
              ? null
              : () => unawaited(
                  showUpdateSourceDialog(context, service: widget.service),
                ),
        ),
      ],
    );
  }

  Future<void> _check() async {
    if (_checking || _applying) return;
    setState(() {
      _checking = true;
      _checkResult = null;
      _applyResult = null;
    });
    try {
      final result = await widget.service.check();
      if (mounted) setState(() => _checkResult = result);
    } on Object {
      if (mounted) {
        setState(
          () => _checkResult = const UpdateCheckResult(
            status: UpdateCheckStatus.failed,
            errorCode: 'check_failed',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _cancelApply() async {
    try {
      await widget.service.cancel();
    } on Object {
      if (mounted) {
        setState(
          () => _applyResult = const UpdateApplyResult(
            status: UpdateApplyStatus.failed,
            errorCode: 'cancel_failed',
          ),
        );
      }
    }
  }

  static Widget _paddedReveal(Widget? child) => Reveal(
    child: child == null
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.lg,
              0,
              ParfaitSpacing.lg,
              ParfaitSpacing.md,
            ),
            child: child,
          ),
  );

  Future<void> _confirmAndApply(
    BuildContext context,
    UpdateRelease release,
  ) async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.aboutUpdateConfirmTitle,
      content: context.l10n.aboutUpdateConfirmDetail,
      confirmLabel: context.l10n.aboutUpdateDownload,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _applying = true;
      _applyResult = null;
    });
    try {
      final result = await widget.service.apply(release, confirmed: true);
      if (mounted) setState(() => _applyResult = result);
    } on Object {
      if (mounted) {
        setState(
          () => _applyResult = const UpdateApplyResult(
            status: UpdateApplyStatus.failed,
            errorCode: 'apply_failed',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }
}

/// A link's text that leaves the app, ending in the glyph that says so,
/// in the text's own size and colour.
class _ExternalLinkText extends StatelessWidget {
  const _ExternalLinkText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: text),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: ParfaitSpacing.xs,
              ),
              child: Icon(
                AppIcons.externalLink,
                size: style.fontSize,
                color: style.color,
                applyTextScaling: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
