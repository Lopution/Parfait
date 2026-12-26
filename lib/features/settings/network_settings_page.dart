import 'dart:async';

import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/app_format.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/settings/settings_action_tile.dart';
import '../../app/widgets/settings/settings_anchor.dart';
import '../../app/widgets/settings/settings_choice_tile.dart';
import '../../app/widgets/settings/settings_control.dart';
import '../../app/widgets/settings/settings_group.dart';
import '../../app/widgets/settings/settings_group_content.dart';
import '../../app/widgets/settings/settings_tile.dart';
import '../../core/image/image_worker.dart' show ImageWorkerRoutes;
import '../../core/image/image_worker_providers.dart';
import '../../core/log.dart';
import '../../core/network/compat/image_route_scores.dart'
    show ImageRouteStanding;
import '../../core/network/compat/network_contracts.dart'
    show NetworkRouteKind, NetworkRedirectException, PixivDestinationPurpose;
import '../../core/network/compat/network_providers.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/network_endpoint_validation.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import 'settings_catalog.dart';
import 'settings_helpers.dart';
import 'settings_page_scaffold.dart';

Widget _refreshTitle(
  BuildContext context,
  String title,
  VoidCallback onRefresh,
) => Row(
  children: [
    Expanded(child: Text(title)),
    EdgeIconButtons(
      children: [
        ParfaitButton.iconCircle(
          icon: UiIcons.refresh,
          iconSize: 20,
          tooltip: context.l10n.refresh,
          onPressed: onRefresh,
        ),
      ],
    ),
  ],
);

/// D3 network settings: the normal page only exposes network mode, the
/// probe entry and the advanced page. Implementation nouns (DoH/ECH/SNI)
/// live on the advanced page, not here.
class NetworkSettingsPage extends ConsumerWidget {
  const NetworkSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'networkSettings',
    childrenBuilder: (context, ref, settings) => [
      SettingsGroup(
        setting: Setting.networkMode,
        title: Text(context.l10n.networkModeListTitle),
        children: [
          for (final mode in const [
            NetworkMode.automatic,
            NetworkMode.compatPrefer,
            NetworkMode.directOnly,
          ])
            _modeTile(
              context,
              settings.networkMode,
              mode,
              () => ref
                  .read(settingsProvider.notifier)
                  .patch((s) => s.copyWith(networkMode: mode)),
            ),
        ],
      ),
      const _ImageSourceSection(),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: AppIcons.network,
            setting: SettingsPageRef.networkProbe,
            onTap: () => openSettingsPage(context, '/settings/network/probe'),
          ),
        ],
      ),
      const _ThirdPartyReachabilitySection(),
      const _EffectiveRoutesSection(),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: AppIcons.filter,
            setting: SettingsPageRef.networkAdvanced,
            onTap: () =>
                openSettingsPage(context, '/settings/network/advanced'),
          ),
        ],
      ),
    ],
  );
}

/// Image-source picker: presets plus a custom https origin with save and
/// probe-test actions. Stateful for the custom input's draft and the
/// in-flight test flag.
class _ImageSourceSection extends ConsumerStatefulWidget {
  const _ImageSourceSection();

  @override
  ConsumerState<_ImageSourceSection> createState() =>
      _ImageSourceSectionState();
}

class _ImageSourceSectionState extends ConsumerState<_ImageSourceSection>
    with SettingsBusyMixin {
  final _customController = TextEditingController();
  final _customFocusNode = FocusNode();
  bool _customDirty = false;
  String? _customError;

  static const _presets = [
    ImageSourceMode.auto,
    ImageSourceMode.normal,
    ImageSourceMode.pixivCat,
    ImageSourceMode.pixivRe,
    ImageSourceMode.pixivNl,
  ];

  @override
  void dispose() {
    _customController.dispose();
    _customFocusNode.dispose();
    super.dispose();
  }

  Future<bool> _selectSource(String source) => persistSettings(
    context,
    () => ref.read(settingsProvider.notifier).selectImageSource(source),
  );

  /// Returns the normalized custom prefix after validating, persisting and
  /// selecting it — or null when the input cannot be a safe https origin.
  /// The destination registry only trusts the *active* selection, so the
  /// candidate must be stored before the policy can route a probe to it.
  Future<String?> _applyCustomInput() async {
    final normalized = ImageMirror.normalizeCustomSource(
      _customController.text,
    );
    if (normalized == null) {
      final message = context.l10n.imageSourceCustomInvalid;
      setState(() => _customError = message);
      reportFieldError(context, _customFocusNode, message);
      return null;
    }
    if (_customError != null) setState(() => _customError = null);
    final saved = await _selectSource(normalized);
    if (!saved || !mounted) return null;
    // Edited during the write: a newer draft.
    setState(
      () => _customDirty =
          ImageMirror.normalizeCustomSource(_customController.text) !=
          normalized,
    );
    return normalized;
  }

  Future<void> _saveCustomSource() => runBusy(tag: #save, () async {
    final normalized = await _applyCustomInput();
    if (normalized != null && mounted) {
      showAppSnackBar(context, context.l10n.saved);
    }
  });

  /// Connectivity check through the real image pipeline: the just-selected
  /// mirror host is allowlisted on the rebuilt policy, and the request runs
  /// the same resolver/route/client pool as on-screen image loads. Any HTTP
  /// response — including an error status — proves the origin answered.
  Future<void> _testMirror() => runBusy(tag: #test, () async {
    final normalized = await _applyCustomInput();
    if (normalized == null || !mounted) return;
    try {
      final client = ref
          .read(pixivNetworkFactoryProvider)
          .client(PixivDestinationPurpose.image);
      final response = await client
          .get(Uri.parse(normalized))
          .timeout(const Duration(seconds: 10));
      if (mounted) {
        showAppSnackBar(
          context,
          context.l10n.imageSourceTestOk('${response.statusCode}'),
        );
      }
    } on NetworkRedirectException catch (error) {
      if (mounted) {
        // The returned status code is the probe's expected output, not raw
        // error text — a redirect answer still describes a reachable host.
        final statusCode = error.statusCode;
        showAppSnackBar(context, context.l10n.imageSourceTestOk('$statusCode'));
      }
    } on Object catch (error) {
      if (mounted) {
        showErrorSnackBar(
          context,
          action: context.l10n.imageSourceTestFailed,
          error: error,
        );
      }
    }
  });

  @override
  Widget build(BuildContext context) {
    final slice = ref.watch(
      settingsProvider.select((async) {
        final s = async.value;
        return s == null
            ? null
            : (
                customImageSource: s.customImageSource,
                imageSourceMode: s.imageSourceMode,
                imageSource: s.imageSource,
              );
      }),
    );
    if (slice == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final customSource = slice.customImageSource ?? '';
    if (!_customDirty && _customController.text != customSource) {
      _customController.text = customSource;
    }
    final isCustom = slice.imageSourceMode == ImageSourceMode.custom;
    final autoWinner = ref.watch(autoImageSourceWinnerProvider);
    return guardDraft(
      dirty: _customDirty,
      child: SettingsGroup(
        setting: Setting.imageSource,
        title: Text(l10n.imageSource),
        children: [
          for (final mode in _presets)
            SettingsChoiceTile(
              title: Text(imageSourceLabel(context, mode)),
              subtitle: switch (mode) {
                ImageSourceMode.pixivCat => Text(
                  l10n.imageSourceUnreachableMainland,
                ),
                ImageSourceMode.auto => Text(
                  autoWinner == null
                      ? l10n.imageSourceAutoPending
                      : l10n.imageSourceAutoWinner(autoWinner),
                ),
                _ => null,
              },
              selected: slice.imageSource == mode.host,
              onTap: () => _selectSource(mode.host),
            ),
          SettingsChoiceTile(
            title: Text(l10n.imageSourceCustom),
            subtitle: Text(
              slice.customImageSource ?? l10n.imageSourceCustomUnset,
            ),
            selected: isCustom,
            onTap: () {
              final saved = slice.customImageSource;
              if (saved != null) {
                unawaited(_selectSource(saved));
              } else {
                _customFocusNode.requestFocus();
              }
            },
          ),
          SettingsGroupContent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: ParfaitSpacing.md,
              children: [
                ParfaitTextField(
                  controller: _customController,
                  focusNode: _customFocusNode,
                  labelText: l10n.imageSourceCustom,
                  helperText: l10n.imageSourceCustomHint,
                  errorText: _customError,
                  onChanged: (_) => setState(() {
                    _customDirty = true;
                    _customError = null;
                  }),
                  onSubmitted: (_) => unawaited(_saveCustomSource()),
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Wrap(
                    spacing: ParfaitSpacing.sm,
                    runSpacing: ParfaitSpacing.sm,
                    children: [
                      ParfaitButton.primary(
                        loading: isBusyWith(#save),
                        onPressed: isBusy ? null : _saveCustomSource,
                        child: Text(l10n.save),
                      ),
                      ParfaitButton.tonal(
                        loading: isBusyWith(#test),
                        onPressed: isBusy ? null : _testMirror,
                        icon: AppIcons.network,
                        child: Text(l10n.imageSourceApplyAndTest),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Common mode tile: selected mode renders the check icon (project style;
/// RadioListTile is deprecated on this Flutter version).
Widget _modeTile(
  BuildContext context,
  NetworkMode current,
  NetworkMode value,
  Future<void> Function() action,
) => SettingsChoiceTile(
  title: Text(switch (value) {
    NetworkMode.automatic => context.l10n.networkModeAutomatic,
    NetworkMode.compatPrefer => context.l10n.networkModeCompatPrefer,
    NetworkMode.directOnly => context.l10n.networkModeDirectOnly,
  }),
  subtitle: Text(switch (value) {
    NetworkMode.automatic => context.l10n.networkModeAutomaticHint,
    NetworkMode.compatPrefer => context.l10n.networkModeCompatPreferHint,
    NetworkMode.directOnly => context.l10n.networkModeDirectOnlyHint,
  }),
  selected: current == value,
  onTap: () => persistSettings(context, action),
);

/// Advanced network settings: implementation-level knobs for power users.
/// Only DoH endpoint override, ECH front host and reset-to-default survive
/// after C17 removed the global insecure switch and C16 removed the native
/// login WebView intercept.
class NetworkAdvancedSettingsPage extends ConsumerStatefulWidget {
  const NetworkAdvancedSettingsPage({super.key});

  @override
  ConsumerState<NetworkAdvancedSettingsPage> createState() =>
      _NetworkAdvancedSettingsPageState();
}

class _NetworkAdvancedSettingsPageState
    extends ConsumerState<NetworkAdvancedSettingsPage>
    with SettingsBusyMixin {
  final _dohController = TextEditingController();
  final _dohFocusNode = FocusNode();
  bool _dohDirty = false;
  String? _dohError;
  final _echHostController = TextEditingController();
  final _echHostFocusNode = FocusNode();
  bool _echHostDirty = false;
  String? _echError;

  @override
  void dispose() {
    _dohController.dispose();
    _dohFocusNode.dispose();
    _echHostController.dispose();
    _echHostFocusNode.dispose();
    super.dispose();
  }

  bool get _dirty => _dohDirty || _echHostDirty;

  /// Page-level draft: one Save commits whichever of the two fields changed.
  /// Every dirty field validates before any write, so an invalid entry never
  /// silently blocks (or partially commits alongside) the other field.
  Future<void> _saveAll() async {
    if (isBusy) return;
    final dohValue = _dohController.text.trim();
    final echValue = _echHostController.text.trim();
    final dohErr =
        _dohDirty &&
            dohValue.isNotEmpty &&
            normalizeDohEndpointOverride(dohValue) == null
        ? context.l10n.networkDohEndpointsInvalid
        : null;
    final echErr =
        _echHostDirty &&
            echValue.isNotEmpty &&
            normalizeEchFrontHost(echValue) == null
        ? context.l10n.networkEchHostInvalid
        : null;
    if (dohErr != null || echErr != null) {
      setState(() {
        _dohError = dohErr;
        _echError = echErr;
      });
      focusFirstFormError(context, [
        (key: null, focusNode: _dohFocusNode, error: dohErr),
        (key: null, focusNode: _echHostFocusNode, error: echErr),
      ]);
      return;
    }
    setState(() {
      _dohError = null;
      _echError = null;
    });
    await runBusy(tag: #save, () async {
      final saved = await persistSettings(context, () async {
        if (_dohDirty) {
          await ref
              .read(settingsProvider.notifier)
              .setDohEndpointOverride(dohValue.isEmpty ? null : dohValue);
        }
        if (_echHostDirty) {
          await ref.read(settingsProvider.notifier).setEchFrontHost(echValue);
        }
      });
      if (saved && mounted) {
        // A field edited during the write holds a newer draft.
        setState(() {
          _dohDirty = _dohDirty && _dohController.text.trim() != dohValue;
          _echHostDirty =
              _echHostDirty && _echHostController.text.trim() != echValue;
        });
        showAppSnackBar(context, context.l10n.saved);
      }
    });
  }

  /// Resetting rewrites three stored fields at once (DoH toggle, DoH
  /// endpoint override, ECH front host), so it asks first —
  /// destructive-lite like the credentials clear.
  Future<void> _resetDefaults() => runBusy(tag: #reset, () async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: context.l10n.networkAdvancedReset,
      content: context.l10n.networkAdvancedResetConfirm,
      confirmLabel: context.l10n.networkAdvancedReset,
    );
    if (!confirmed || !mounted) return;
    final saved = await persistSettings(
      context,
      () => ref
          .read(settingsProvider.notifier)
          .patch(
            (s) => s.copyWith(
              enableDoh: true,
              dohEndpointOverride: null,
              echFrontHost: AppSettings.defaultEchFrontHost,
            ),
          ),
    );
    if (saved && mounted) {
      _dohController.text = ref.read(dohEndpointsProvider).join(', ');
      _echHostController.text = AppSettings.defaultEchFrontHost;
      setState(() {
        _dohDirty = false;
        _echHostDirty = false;
        _dohError = null;
        _echError = null;
      });
      showAppSnackBar(context, context.l10n.saved);
    }
  });

  @override
  Widget build(BuildContext context) => SettingsLoadedPage(
    titleKey: 'networkAdvanced',
    dirty: _dirty,
    childrenBuilder: (context, ref, settings) {
      final endpoints = ref.watch(dohEndpointsProvider).join(', ');
      if (!_dohDirty && _dohController.text != endpoints) {
        _dohController.text = endpoints;
      }
      final echHost = settings.echFrontHost;
      if (!_echHostDirty && _echHostController.text != echHost) {
        _echHostController.text = echHost;
      }
      final l10n = context.l10n;
      return [
        // Instant-save toggle stays separate from the draft Save card (SET-09).
        SettingsGroup(
          children: [
            SettingsControl(
              setting: Setting.dohEnabled,
              subtitle: Text(l10n.networkDohHint),
              value: settings.enableDoh,
              onChanged: persistSettingUpdate(
                context,
                ref,
                (s, v) => s.copyWith(enableDoh: v),
              ),
            ),
          ],
        ),
        // One card: Save commits both fields, so they share it.
        SettingsGroup(
          children: [
            SettingsGroupContent(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: ParfaitSpacing.md,
                children: [
                  anchorSettingsRow(
                    Setting.dohEndpoints,
                    ParfaitTextField(
                      controller: _dohController,
                      focusNode: _dohFocusNode,
                      minLines: 2,
                      maxLines: null,
                      labelText: l10n.networkDohEndpoints,
                      helperText: l10n.networkDohEndpointsHint,
                      errorText: _dohError,
                      onChanged: (_) => setState(() {
                        _dohDirty = true;
                        _dohError = null;
                      }),
                    ),
                  ),
                  anchorSettingsRow(
                    Setting.echFrontHost,
                    ParfaitTextField(
                      controller: _echHostController,
                      focusNode: _echHostFocusNode,
                      textInputAction: TextInputAction.done,
                      labelText: l10n.networkEchFrontHost,
                      helperText: l10n.networkEchFrontHostHint,
                      errorText: _echError,
                      onChanged: (_) => setState(() {
                        _echHostDirty = true;
                        _echError = null;
                      }),
                      onSubmitted: (_) {
                        if (_dirty) unawaited(_saveAll());
                      },
                    ),
                  ),
                  ParfaitButton.primary(
                    loading: isBusyWith(#save),
                    onPressed: _dirty && !isBusy ? _saveAll : null,
                    child: Text(l10n.save),
                  ),
                ],
              ),
            ),
          ],
        ),
        SettingsGroup(
          children: [
            SettingsActionTile(
              icon: UiIcons.reset,
              setting: Setting.networkAdvancedReset,
              trailing: isBusyWith(#reset) ? const SettingsRowSpinner() : null,
              enabled: !isBusy,
              onTap: _resetDefaults,
            ),
          ],
        ),
      ];
    },
  );
}

/// Per-host route kinds the ladder has settled on for this network
/// identity, and how pixiv's image route candidates score on it. Not
/// reactive — route memory changes mid-request — so the section snapshots
/// on build and refreshes on demand.
class _EffectiveRoutesSection extends ConsumerStatefulWidget {
  const _EffectiveRoutesSection();

  @override
  ConsumerState<_EffectiveRoutesSection> createState() =>
      _EffectiveRoutesSectionState();
}

class _EffectiveRoutesSectionState
    extends ConsumerState<_EffectiveRoutesSection> {
  Map<String, NetworkRouteKind> _routes = const {};

  /// Images load through the worker isolate's own policy, so its routes
  /// are a separate answer that arrives later.
  ImageWorkerRoutes _imageRoutes = (hosts: const {}, images: const []);
  var _refreshes = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    setState(() {
      _routes = ref.read(networkAccessPolicyProvider).effectiveRouteSnapshot();
    });
    unawaited(_refreshImageRoutes(++_refreshes));
  }

  Future<void> _refreshImageRoutes(int refresh) async {
    final worker = ref.read(imageWorkerProvider);
    ImageWorkerRoutes routes;
    try {
      routes = await worker.routeSnapshot();
    } on Object catch (error) {
      log('image worker routes unavailable: $error');
      routes = (hosts: const {}, images: const []);
    }
    if (!mounted || refresh != _refreshes) return;
    setState(() => _imageRoutes = routes);
  }

  String _kindLabel(BuildContext context, NetworkRouteKind kind) =>
      switch (kind) {
        NetworkRouteKind.direct => context.l10n.networkRouteKindDirect,
        NetworkRouteKind.ech => context.l10n.networkProbeStepEch,
        NetworkRouteKind.dohRealSni => context.l10n.networkProbeStepDoh,
        NetworkRouteKind.noSni => context.l10n.networkProbeStepNoSni,
        NetworkRouteKind.bootstrapNoSni => context.l10n.networkRouteKindCompat,
      };

  Widget _routeRow(
    BuildContext context, {
    required String title,
    String? subtitle,
    String? trailing,
  }) => ParfaitRow(
    dense: true,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    trailing: trailing == null
        ? null
        : Text(trailing, style: ParfaitTheme.of(context).typography.bodySmall),
  );

  Widget _routeTile(
    BuildContext context,
    MapEntry<String, NetworkRouteKind> route, {
    bool images = false,
  }) => _routeRow(
    context,
    title: route.key,
    subtitle: images ? context.l10n.networkRouteForImages : null,
    trailing: _kindLabel(context, route.value),
  );

  /// A pixiv image route candidate: a Cloudflare front by number and colo,
  /// never by address, its cost per 100 KB and its share of failures, and
  /// whether visible images load through it now.
  Widget _candidateTile(BuildContext context, ImageRouteStanding standing) {
    final l10n = context.l10n;
    return _routeRow(
      context,
      title: switch ((standing.cloudflare, standing.colo)) {
        (final number?, final colo?) => l10n.networkImageRouteCloudflareColo(
          number,
          colo,
        ),
        (final number?, null) => l10n.networkImageRouteCloudflare(number),
        (null, _) => l10n.networkImageRouteOrigin,
      },
      subtitle: l10n.networkImageRouteScore(
        AppFormat.decimal(context, standing.cost),
        (standing.failureShare * 100).round(),
      ),
      trailing: standing.inUse ? l10n.networkImageRouteInUse : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final empty =
        _routes.isEmpty &&
        _imageRoutes.hosts.isEmpty &&
        _imageRoutes.images.isEmpty;
    return SettingsGroup(
      setting: Setting.networkEffectiveRoutes,
      title: _refreshTitle(
        context,
        context.l10n.networkEffectiveRoutes,
        _refresh,
      ),
      // Nothing to list says so under the heading, not on a card to press.
      footer: empty ? Text(context.l10n.networkEffectiveRoutesEmpty) : null,
      children: [
        for (final route in _routes.entries) _routeTile(context, route),
        for (final route in _imageRoutes.hosts.entries)
          _routeTile(context, route, images: true),
        for (final standing in _imageRoutes.images)
          _candidateTile(context, standing),
      ],
    );
  }
}

/// Reachability of the app's third-party exits (reverse-image engines,
/// translation). These go through ordinary system routing — a user
/// VPN/TUN applies — and deliberately never touch the Pixiv ladder.
class _ThirdPartyReachabilitySection extends StatefulWidget {
  const _ThirdPartyReachabilitySection();

  @override
  State<_ThirdPartyReachabilitySection> createState() =>
      _ThirdPartyReachabilitySectionState();
}

enum _Reachability { checking, reachable, unreachable }

class _ThirdPartyReachabilitySectionState
    extends State<_ThirdPartyReachabilitySection> {
  static const _targets = {
    'SauceNAO': 'saucenao.com',
    'ascii2d': 'ascii2d.net',
    'Google Translate': 'translate.googleapis.com',
  };

  static const _timeout = Duration(seconds: 5);

  final Map<String, _Reachability> _status = {
    for (final name in _targets.keys) name: _Reachability.checking,
  };

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    setState(() {
      for (final name in _targets.keys) {
        _status[name] = _Reachability.checking;
      }
    });
    await Future.wait(
      _targets.entries.map((entry) async {
        final client = http.Client();
        var result = _Reachability.unreachable;
        try {
          // Any HTTP status — even an error page — proves reachability;
          // the probe measures transport, not service health.
          await client.head(Uri.https(entry.value, '/')).timeout(_timeout);
          result = _Reachability.reachable;
        } on Object {
          // unreachable
        } finally {
          client.close();
        }
        if (mounted) setState(() => _status[entry.key] = result);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = ParfaitTheme.of(context);
    return SettingsGroup(
      setting: Setting.networkThirdParty,
      title: _refreshTitle(context, l10n.networkThirdParty, _check),
      children: [
        for (final entry in _targets.entries)
          ParfaitRow(
            dense: true,
            title: Text(entry.key),
            subtitle: Text(entry.value),
            trailing: () {
              final (label, color) = switch (_status[entry.key]) {
                _Reachability.reachable => (
                  l10n.networkReachable,
                  theme.colors.accentText,
                ),
                _Reachability.unreachable => (
                  l10n.networkUnreachable,
                  theme.colors.danger,
                ),
                _ => (l10n.networkChecking, null),
              };
              return Text(
                label,
                style: color == null
                    ? theme.typography.bodySmall
                    : theme.typography.bodySmall.copyWith(color: color),
              );
            }(),
          ),
      ],
    );
  }
}
