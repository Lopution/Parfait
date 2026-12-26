import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/layout/form_factor.dart';
import '../../app/motion/motion_tokens.dart';
import '../../app/navigation/func_page.dart';
import '../../app/scroll_behavior.dart' show platformScrollbar;
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/scroll_edge_fade.dart';
import '../../app/widgets/settings_load_error.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../core/download/download_destination.dart';
import '../../core/download/naming_rule.dart';
import '../../core/platform/platform_caps.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import '../../app/widgets/settings/persist_settings.dart';
import 'saf_tree_name.dart';

export '../../app/widgets/settings/persist_settings.dart';

/// Soft-gray paper canvas (`surfaceContainerLow`) for light-mode Settings and
/// Me pages so borderless pure-white superellipse [SettingsCard]s stand out
/// cleanly while gallery canvases stay on `#FAFAFA`. Returns `null` in dark
/// mode to inherit the dark or OLED pure-black scaffold background.
Color? settingsPageSurface(BuildContext context) {
  final theme = ParfaitTheme.of(context);
  return theme.isDark ? null : theme.colors.surfaces.pageGrouped;
}

/// The settings column cap (D1): [ContentWidths.settings] (`600dp`), centered
/// on standalone pages and start-aligned inside wide master-detail panes so
/// header actions align flush with cards while [ParfaitScrollbar] stays flush
/// at the viewport right edge.
Widget settingsNarrowBody(Widget child) => _SettingsNarrowBody(child: child);

class _SettingsNarrowBody extends StatefulWidget {
  const _SettingsNarrowBody({required this.child});

  final Widget child;

  @override
  State<_SettingsNarrowBody> createState() => _SettingsNarrowBodyState();
}

class _SettingsNarrowBodyState extends State<_SettingsNarrowBody> {
  ScrollController? _fallbackController;

  static final Set<TargetPlatform> _allPlatforms = TargetPlatform.values
      .toSet();

  ScrollController _ensureFallback() =>
      _fallbackController ??= ScrollController();

  @override
  void dispose() {
    _fallbackController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller =
        PrimaryScrollController.maybeOf(context) ?? _ensureFallback();
    final embedded = SettingsDetailScope.maybeOf(context) != null;
    final paperColor = settingsPageSurface(context);
    final platform = FormFactor.targetPlatformOf(context);
    final innerBehavior = ScrollConfiguration.of(
      context,
    ).copyWith(scrollbars: false);
    Widget body = Align(
      alignment: embedded ? AlignmentDirectional.topStart : Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: ContentWidths.settings),
        child: widget.child,
      ),
    );
    if (embedded) {
      body = ScrollEdgeFade(
        axis: Axis.vertical,
        fadeExtent: ParfaitSpacing.lg,
        child: body,
      );
    }
    body = PrimaryScrollController(
      controller: controller,
      scrollDirection: Axis.vertical,
      automaticallyInheritForPlatforms: _allPlatforms,
      child: platformScrollbar(
        platform,
        ScrollConfiguration(behavior: innerBehavior, child: body),
        ScrollableDetails(
          direction: AxisDirection.down,
          controller: controller,
        ),
      ),
    );
    body = SurfaceScope(canvas: SurfaceCanvas.grouped, child: body);
    if (paperColor != null) {
      body = ColoredBox(color: paperColor, child: body);
    }
    return body;
  }
}

/// Tracks whether any [guardDraft] descendant inside a wide settings detail
/// pane currently holds unsaved changes, so category switches and outer pops
/// can prompt via [confirmDiscardDraft] before discarding them.
class SettingsDraftRegistry extends ChangeNotifier {
  final Set<Object> _dirtyTokens = <Object>{};
  bool _notifyScheduled = false;
  bool _confirmingLeave = false;
  bool _disposed = false;

  bool get hasDirtyDraft => _dirtyTokens.isNotEmpty;

  /// Prompts via [confirmDiscardDraft] when any registered form is dirty,
  /// deduplicating overlapping prompts while a confirmation dialog is open.
  Future<bool> confirmDiscardIfDirty(BuildContext context) async {
    if (!hasDirtyDraft) return true;
    if (_confirmingLeave) return false;
    _confirmingLeave = true;
    try {
      return await confirmDiscardDraft(context);
    } finally {
      _confirmingLeave = false;
    }
  }

  void setDirty(Object token, bool dirty) {
    final before = _dirtyTokens.isNotEmpty;
    dirty ? _dirtyTokens.add(token) : _dirtyTokens.remove(token);
    if (before != _dirtyTokens.isNotEmpty) _scheduleNotify();
  }

  void unregister(Object token) => setDirty(token, false);

  void _scheduleNotify() {
    if (_disposed) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (_notifyScheduled) return;
      _notifyScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notifyScheduled = false;
        if (!_disposed) notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _dirtyTokens.clear();
    super.dispose();
  }
}

/// Wraps the wide master-detail settings shell with a [PopScope] that pops the
/// nested detail navigator first and otherwise guards dirty forms registered
/// in [draftRegistry] via [confirmDiscardDraft].
Widget settingsMasterPopScope({
  required SettingsDraftRegistry draftRegistry,
  required bool detailCanPop,
  required GlobalKey<NavigatorState> detailNavigatorKey,
  required Widget child,
}) => ListenableBuilder(
  listenable: draftRegistry,
  builder: (context, _) => PopScope(
    canPop: !detailCanPop && !draftRegistry.hasDirtyDraft,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) return;
      if (detailCanPop) {
        unawaited(detailNavigatorKey.currentState?.maybePop());
        return;
      }
      final navigator = Navigator.of(context);
      unawaited(
        draftRegistry.confirmDiscardIfDirty(context).then((leave) {
          if (leave && navigator.mounted) navigator.pop();
        }),
      );
    },
    child: child,
  ),
);

/// Draft-form leave guard (same PopScope contract as ProfileEditPage):
/// a clean form pops directly; a dirty one asks via [confirmDiscardDraft]
/// before the route is dropped. When hosted inside a wide settings detail
/// pane, it also reports dirty state to the enclosing [SettingsDraftRegistry].
Widget guardDraft({required bool dirty, required Widget child}) =>
    _DraftGuard(dirty: dirty, child: child);

class _DraftGuard extends StatefulWidget {
  const _DraftGuard({required this.dirty, required this.child});

  final bool dirty;
  final Widget child;

  @override
  State<_DraftGuard> createState() => _DraftGuardState();
}

class _DraftGuardState extends State<_DraftGuard> {
  SettingsDraftRegistry? _registry;

  void _syncRegistry(SettingsDraftRegistry? next) {
    if (!identical(_registry, next)) {
      _registry?.unregister(this);
      _registry = next;
    }
    _registry?.setDirty(this, widget.dirty);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRegistry(SettingsDetailScope.draftRegistryOf(context));
  }

  @override
  void didUpdateWidget(covariant _DraftGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dirty != widget.dirty) {
      _registry?.setDirty(this, widget.dirty);
    }
  }

  @override
  void dispose() {
    _registry?.unregister(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(
          confirmDiscardDraft(context).then((leave) {
            if (leave && context.mounted) Navigator.of(context).pop();
          }),
        );
      },
      child: widget.child,
    );
  }
}

/// Persists a value-change callback against [settingsProvider].
ValueChanged<T> persistSetting<T>(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function(SettingsController notifier, T value) write,
) =>
    (value) => unawaited(
      persistSettings(
        context,
        () => write(ref.read(settingsProvider.notifier), value),
      ),
    );

/// Persists a direct [AppSettings] field update against [settingsProvider].
ValueChanged<T> persistSettingUpdate<T>(
  BuildContext context,
  WidgetRef ref,
  AppSettings Function(AppSettings settings, T value) transform,
) => persistSetting(
  context,
  ref,
  (notifier, value) => notifier.patch((s) => transform(s, value)),
);

/// Persists a tap that updates [AppSettings] directly.
VoidCallback persistSettingTap(
  BuildContext context,
  WidgetRef ref,
  AppSettings Function(AppSettings settings) transform,
) =>
    () => unawaited(
      persistSettings(
        context,
        () => ref.read(settingsProvider.notifier).patch(transform),
      ),
    );

/// Resolves [PlatformCaps] for [context], honoring [WindowEnvironmentOverride].
PlatformCaps settingsPlatformCaps(BuildContext context) =>
    PlatformCaps.fromTargetPlatform(FormFactor.targetPlatformOf(context));

/// Scrolls to, focuses, and announces a single invalid form field.
void reportFieldError(BuildContext context, FocusNode node, String message) =>
    unawaited(revealFormError(context, focusNode: node, announcement: message));

/// Shared re-entry lock for settings forms, pickers, and dialogs.
mixin SettingsBusyMixin<T extends StatefulWidget> on State<T> {
  Object? _busyTag;

  bool get isBusy => _busyTag != null;
  bool isBusyWith(Object tag) => _busyTag == tag;

  void setBusyTag(Object tag) {
    if (mounted) setState(() => _busyTag = tag);
  }

  Future<R?> runBusy<R>(
    Future<R> Function() action, {
    Object tag = true,
  }) async {
    if (isBusy) return null;
    setState(() => _busyTag = tag);
    try {
      return await action();
    } finally {
      if (mounted) setState(() => _busyTag = null);
    }
  }
}

/// Standard vertical [DeferredCacheListView] wrapped in [SmoothWheelScroll]
/// for settings and Me dashboard lists.
Widget settingsScrollList({
  required List<Widget> children,
  double topPadding = ParfaitSpacing.sm,
}) => SmoothWheelScroll(
  builder: (_, controller, physics) => DeferredCacheListView(
    controller: controller,
    physics: physics,
    scrollCacheExtent: const ScrollCacheExtent.pixels(2000),
    padding: EdgeInsets.only(top: topPadding, bottom: ParfaitSpacing.xl),
    children: children,
  ),
);

/// The dirty-leave dialog: 取消 keeps editing, the filled button discards
/// the draft. Keys are shared with the profile edit flow so the wording
/// stays identical wherever the guard appears.
Future<bool> confirmDiscardDraft(BuildContext context) => showAppConfirmDialog(
  context,
  title: context.l10n.profileEditLeaveTitle,
  content: context.l10n.profileEditLeaveDetail,
  confirmLabel: context.l10n.profileEditLeaveConfirm,
);

Widget settingsUnavailable(
  BuildContext context,
  WidgetRef ref,
  AsyncValue<AppSettings> state, {
  required String titleKey,
}) {
  final paperSurface = settingsPageSurface(context);
  return ParfaitScaffold(
    backgroundColor: paperSurface,
    appBar: AppTopBar(
      backgroundColor: paperSurface,
      contentWidth: ContentWidths.settings,
      title: Text(settingsText(context, titleKey)),
    ),
    body: state.when(
      loading: () => const FeedLoading(),
      error: (error, _) => SettingsLoadError(
        error: error,
        onRetry: () => ref.read(settingsProvider.notifier).reload(),
      ),
      // AsyncData<AppSettings> is never null; this branch only keeps the
      // helper total if the provider implementation changes later.
      data: (_) => const SizedBox.shrink(),
    ),
  );
}

/// Inherited hook for the wide master-detail settings host: subpages pushed
/// inside the detail pane stay on its nested [Navigator] instead of pushing
/// onto the root router over the split layout, and embedded draft forms report
/// dirty state to [draftRegistry].
class SettingsDetailScope extends InheritedWidget {
  const SettingsDetailScope({
    super.key,
    required this.onPush,
    this.draftRegistry,
    required super.child,
  });

  final Future<void> Function(String location) onPush;
  final SettingsDraftRegistry? draftRegistry;

  static Future<void> Function(String location)? maybeOf(
    BuildContext context,
  ) =>
      context.dependOnInheritedWidgetOfExactType<SettingsDetailScope>()?.onPush;

  static SettingsDraftRegistry? draftRegistryOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<SettingsDetailScope>()
      ?.draftRegistry;

  @override
  bool updateShouldNotify(SettingsDetailScope oldWidget) =>
      onPush != oldWidget.onPush || draftRegistry != oldWidget.draftRegistry;
}

Future<void> pushSettingsPage(BuildContext context, String path) {
  final detailPush = SettingsDetailScope.maybeOf(context);
  if (detailPush != null) return detailPush(path);
  return context.push<void>(path);
}

void openSettingsPage(BuildContext context, String path) {
  unawaited(pushSettingsPage(context, path));
}

/// Observes the embedded master-detail settings navigator so the master pane's
/// `PopScope` stays synced with nested push/pop depth.
class SettingsDetailStackObserver extends NavigatorObserver {
  SettingsDetailStackObserver(this.onChanged);

  final VoidCallback onChanged;

  void _notify() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => onChanged());

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _notify();
}

/// Supported app languages as (native display name, BCP-47 tag) pairs —
/// the language page lists them and the settings root reuses the table
/// for the current-value summary. Native names are locale-independent
/// on purpose: the picker must be readable in any UI language.
const List<(String, String)> languageItems = [
  ('简体中文', 'zh-CN'),
  ('English', 'en-US'),
  ('日本語', 'ja-JP'),
  ('Русский', 'ru-RU'),
];

/// Native display name for [tag]; falls back to the raw tag so an
/// unexpected persisted value stays visible instead of blanking out.
String languageDisplayName(String tag) {
  for (final (name, itemTag) in languageItems) {
    if (itemTag == tag) return name;
  }
  return tag;
}

String themeModeLabel(BuildContext context, int themeCode) =>
    switch (themeCode) {
      AppSettings.darkTheme => context.l10n.dark,
      AppSettings.lightTheme => context.l10n.light,
      _ => context.l10n.system,
    };

String imageSourceLabel(BuildContext context, ImageSourceMode mode) =>
    switch (mode) {
      ImageSourceMode.auto => context.l10n.imageSourceAuto,
      ImageSourceMode.normal => context.l10n.imageSourceNormal,
      ImageSourceMode.pixivCat => context.l10n.imageSourcePixivCat,
      ImageSourceMode.pixivRe => context.l10n.imageSourcePixivRe,
      ImageSourceMode.pixivNl => context.l10n.imageSourcePixivNl,
      ImageSourceMode.custom => context.l10n.imageSourceCustom,
    };

String animationSpeedLabel(BuildContext context, AnimationSpeed speed) =>
    switch (speed) {
      AnimationSpeed.fast => context.l10n.animationSpeedFast,
      AnimationSpeed.normal => context.l10n.animationSpeedNormal,
      AnimationSpeed.slow => context.l10n.animationSpeedSlow,
    };

String networkModeLabel(BuildContext context, NetworkMode mode) =>
    switch (mode) {
      NetworkMode.automatic => context.l10n.networkModeAutomatic,
      NetworkMode.compatPrefer => context.l10n.networkModeCompatPrefer,
      NetworkMode.directOnly => context.l10n.networkModeDirectOnly,
    };

String translationProviderLabel(
  BuildContext context,
  TranslationProvider provider,
) => switch (provider) {
  TranslationProvider.disabled => context.l10n.translateDisabled,
  TranslationProvider.baidu => context.l10n.translateBaidu,
  TranslationProvider.translationLlm => context.l10n.translateLlm,
  TranslationProvider.google => context.l10n.translateGoogle,
  TranslationProvider.indexTranslate => context.l10n.translateIndex,
};

String namingPresetLabel(BuildContext context, NamingPreset preset) =>
    switch (preset) {
      NamingPreset.id => context.l10n.namingPresetId,
      NamingPreset.artistTitleId => context.l10n.namingPresetArtistTitleId,
      NamingPreset.titleId => context.l10n.namingPresetTitleId,
      NamingPreset.custom => context.l10n.namingPresetCustom,
    };

String downloadSubfolderModeLabel(
  BuildContext context,
  DownloadSubfolderMode mode,
) => switch (mode) {
  DownloadSubfolderMode.none => context.l10n.downloadSubfolderNone,
  DownloadSubfolderMode.byArtist => context.l10n.downloadSubfolderByArtist,
  DownloadSubfolderMode.byArtistAndSeries =>
    context.l10n.downloadSubfolderByArtistAndSeries,
};

String downloadDestinationLabel(
  BuildContext context,
  DownloadDestination destination,
) {
  final l10n = context.l10n;
  final isDesktop = settingsPlatformCaps(context).isDesktop;
  return switch (destination.kind) {
    DownloadDestinationKind.pixivAlbum =>
      (isDesktop
              ? l10n.saveLocationDesktopDefaultFolder
              : l10n.saveLocationPixivAlbum)
          .replaceFirst('（默认）', '（\u2060默\u2060认\u2060）'),
    DownloadDestinationKind.customAlbum =>
      '${isDesktop ? l10n.saveLocationDesktopCustomSubfolder : l10n.saveLocationCustomAlbum} '
          '(${destination.customAlbumName})',
    DownloadDestinationKind.safFolder => switch (destination.safTreeUri) {
      final uri? when uri.isNotEmpty => safTreeDisplayName(l10n, uri),
      _ =>
        isDesktop
            ? l10n.saveLocationDesktopCustomFolder
            : l10n.saveLocationSafFolder,
    },
  };
}

String novelExportDestinationLabel(
  BuildContext context, {
  required DownloadDestination globalDestination,
  required String? novelSafTreeUri,
}) {
  if (novelSafTreeUri != null && novelSafTreeUri.isNotEmpty) {
    return safTreeDisplayName(context.l10n, novelSafTreeUri);
  }
  return novelExportDefaultLabel(context, globalDestination: globalDestination);
}

String novelExportDefaultLabel(
  BuildContext context, {
  required DownloadDestination globalDestination,
}) {
  final isDesktop = settingsPlatformCaps(context).isDesktop;
  if (isDesktop || globalDestination.isSafFolder) {
    return context.l10n.novelExportFollowSummary(
      downloadDestinationLabel(context, globalDestination),
    );
  }
  return context.l10n.novelExportNotSet;
}

/// Builds a route inside wide `SettingsPage`'s nested detail [Navigator].
/// Uses [FuncPage] on iOS so nested detail routes support interactive
/// left-edge swipe-back (TRANS-02), and a fast fade elsewhere.
Route<void> buildSettingsDetailRoute(
  BuildContext context, {
  required String location,
  required Widget page,
  bool instant = false,
  bool fadeOnly = false,
}) {
  if (!fadeOnly && settingsPlatformCaps(context).usesEdgeBackSwipe) {
    return (instant
            ? FuncPage<void>(
                name: location,
                transitionDuration: Duration.zero,
                child: page,
              )
            : FuncPage<void>(name: location, child: page))
        .createRoute(context);
  }
  final duration = instant
      ? Duration.zero
      : MotionTokens.resolve(context, MotionTokens.desktopPageTransition);
  return PageRouteBuilder<void>(
    settings: RouteSettings(name: location),
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    pageBuilder: (_, _, _) => page,
    transitionsBuilder: (_, animation, _, child) {
      final reversing = animation.status == AnimationStatus.reverse;
      final curved = animation.drive(
        CurveTween(
          curve: reversing
              ? MotionTokens.stateFadeCurve.flipped
              : MotionTokens.stateFadeCurve,
        ),
      );
      return IgnorePointer(
        ignoring: reversing,
        child: DirectFadeTransition(opacity: curved, child: child),
      );
    },
  );
}
