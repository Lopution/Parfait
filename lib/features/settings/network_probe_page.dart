import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../app/motion/reveal.dart';
import '../../app/ui/ui.dart';

import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/settings/settings_group.dart';
import '../../app/widgets/settings/settings_group_content.dart';
import '../../core/network/compat/network_contracts.dart' hide NetworkMode;
import '../../core/network/compat/network_policy.dart';
import '../../core/network/compat/network_probe.dart';
import '../../core/network/compat/network_providers.dart';
import '../../core/network/compat/secure_resolver.dart';
import '../../core/network/compat/secure_resolver_support.dart';
import '../../core/network/pixiv_client_identity.dart';
import '../../core/settings/app_settings.dart' show NetworkMode;
import '../../core/settings/settings_controller.dart';
import '../../core/log.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';
import 'settings_helpers.dart';
import 'settings_page_scaffold.dart';
import '../../app/clipboard.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

String _probeText(BuildContext context, String key) {
  return l10nLookup(context.l10n, key);
}

String _probeStepLine(BuildContext context, NetworkProbeStep step) {
  final nameKey = switch (step.name) {
    'system-dns' => 'networkProbeStepSystemDns',
    'doh' => 'networkProbeStepDoh',
    'tcp' => 'networkProbeStepTcp',
    'tls' => 'networkProbeStepTls',
    'http' => 'networkProbeStepHttp',
    'ech' => 'networkProbeStepEch',
    'no-sni' => 'networkProbeStepNoSni',
    _ => null,
  };
  final statusKey = step.skipped
      ? 'networkProbeStepSkipped'
      : step.ok
      ? 'networkProbeStepOk'
      : 'networkProbeStepFailed';
  final name = nameKey == null ? step.name : _probeText(context, nameKey);
  return '$name: ${_probeText(context, statusKey)} — ${step.detail} '
      '(${step.duration.inMilliseconds}ms)';
}

/// 分层网络探测页（大陆连通性测量仪器）。
///
/// 对 4 个 Pixiv 自有主机逐层跑：系统 DNS → DoH → TCP → TLS(真实 SNI) →
/// 最小请求。结果决定 Phase 2（省 SNI native 传输）是否需要存在，因此
/// 报告必须可复制、逐层可观察。
class NetworkProbePage extends ConsumerStatefulWidget {
  const NetworkProbePage({super.key, @visibleForTesting this.systemLookup});

  @visibleForTesting
  final Future<List<InternetAddress>> Function(String host)? systemLookup;

  @override
  ConsumerState<NetworkProbePage> createState() => _NetworkProbePageState();
}

class _NetworkProbePageState extends ConsumerState<NetworkProbePage> {
  /// Recomputed each build/run so a freshly selected image mirror appears
  /// immediately — the active mirror's hosts are allowlisted on the
  /// policy registry, so the probe can measure them directly. A mirror can
  /// list an origin host again (the default one does): each host is probed
  /// once.
  List<({String host, PixivDestinationPurpose purpose})> get _targets {
    final seen = <String>{};
    return [
      for (final target in [
        (
          host: PixivClientIdentity.appApiBase.host,
          purpose: PixivDestinationPurpose.appApi,
        ),
        (
          host: PixivClientIdentity.oauthHost,
          purpose: PixivDestinationPurpose.oauth,
        ),
        for (final imageHost in PixivClientIdentity.downloadHosts)
          (host: imageHost, purpose: PixivDestinationPurpose.image),
        for (final mirrorHost in ref.read(imageMirrorProvider).extraHosts)
          (host: mirrorHost, purpose: PixivDestinationPurpose.image),
      ])
        if (seen.add(target.host)) target,
    ];
  }

  final Map<String, NetworkProbeReport?> _finished = {};
  final Map<String, Object> _errors = {};
  bool _running = false;
  _ProbeCancelSignal? _activeCancel;

  @override
  void dispose() {
    _activeCancel?.cancel();
    super.dispose();
  }

  Future<NetworkProbeEnvironment> _probeEnvironment(
    NetworkAccessPolicy policy,
  ) async {
    // Read providers before the await: the page may be gone afterwards.
    final dohEndpoints = ref.read(dohEnabledProvider)
        ? List<String>.from(ref.read(dohEndpointsProvider))
        : const <String>[];
    final package = await PackageInfo.fromPlatform();
    return NetworkProbeEnvironment(
      probedAtUtc: DateTime.now().toUtc(),
      appVersion: '${package.version}+${package.buildNumber}',
      operatingSystem: Platform.operatingSystem,
      operatingSystemVersion: Platform.operatingSystemVersion,
      networkMode: policy.mode.name,
      dohEndpoints: dohEndpoints,
      echFrontHost: policy.echFrontHost,
    );
  }

  Future<void> _runAll() async {
    if (_running) return;
    _activeCancel?.cancel();
    final cancel = _activeCancel = _ProbeCancelSignal();
    // Snapshot all provider values before the first await so dispose() mid-run
    // never touches `ref` after unmount.
    final policy = ref.read(networkAccessPolicyProvider);
    final targets = _targets;
    setState(() {
      _running = true;
      _finished.clear();
      _errors.clear();
    });
    try {
      final environment = await _probeEnvironment(policy);
      if (!mounted || cancel.isCancelled) return;
      await Future.wait([
        for (final target in targets)
          _runOne(policy, target, environment, cancel).catchError((
            Object error,
          ) {
            log('probe ${target.host} failed: $error');
            if (mounted) {
              setState(() => _errors[target.host] = error);
            }
          }),
      ]);
    } finally {
      if (identical(_activeCancel, cancel)) _activeCancel = null;
      if (mounted) setState(() => _running = false);
    }
  }

  Future<HttpProbeResponse> _probeRoute({
    required NetworkAccessPolicy policy,
    required PixivDestinationPurpose purpose,
    required NetworkRouteKind routeKind,
    required Uri uri,
    required NetworkCancelSignal cancelSignal,
    required String label,
    InternetAddress? address,
    List<int>? echConfig,
  }) async {
    if (cancelSignal.isCancelled) {
      throw NetworkProbeLayerException('$label cancelled');
    }
    try {
      final res = await policy.probeRoute(
        purpose: purpose,
        routeKind: routeKind,
        uri: uri,
        timeout: const Duration(seconds: 8),
        address: address,
        echConfig: echConfig,
        cancelSignal: cancelSignal,
      );
      if (res.statusCode case final status? when res.failureKind == null) {
        return HttpProbeResponse(
          status,
          elapsedMs: res.elapsedMs.toInt(),
          resolvedIp: res.resolvedIp,
          dnsSource: dnsSourceFromDto(res.dnsSource),
          echUsed: res.echUsed,
        );
      }
      final parts = <String>[
        if (res.failureKind != null) 'kind=${res.failureKind!.name}',
        if (res.resolvedIp != null) 'ip=${res.resolvedIp}',
        'dns=${res.dnsSource.name}',
        'ech=${res.echUsed}',
        '${res.elapsedMs}ms',
        if (res.errorMessage != null && res.errorMessage!.isNotEmpty)
          res.errorMessage!,
      ];
      throw NetworkProbeLayerException('$label failed (${parts.join(', ')})');
    } on NetworkProbeLayerException {
      rethrow;
    } on Object catch (error) {
      throw NetworkProbeLayerException('$label failed: $error');
    }
  }

  Future<void> _runOne(
    NetworkAccessPolicy policy,
    ({String host, PixivDestinationPurpose purpose}) target,
    NetworkProbeEnvironment environment,
    NetworkCancelSignal cancelSignal,
  ) async {
    final resolver = policy.resolver;
    final report = await NetworkProbe.run(
      host: target.host,
      purpose: target.purpose,
      registry: policy.registry,
      dohResolver: resolver,
      revision: policy.revision,
      cancelSignal: cancelSignal,
      systemLookup: widget.systemLookup,
      timeoutPerLayer: const Duration(seconds: 8),
      // Isolated single-route probes over Rust `policy_probe_route`: zero
      // ladder fallback and zero mutation to production `PolicyState`.
      minimalRequest: (uri) => _probeRoute(
        policy: policy,
        purpose: target.purpose,
        routeKind: NetworkRouteKind.direct,
        uri: uri,
        cancelSignal: cancelSignal,
        label: 'direct probe',
      ),
      echConfigLookup: resolver is EchConfigResolver
          ? () async {
              if (cancelSignal.isCancelled) {
                throw const NetworkProbeLayerException(
                  'ECH config lookup cancelled',
                );
              }
              try {
                return await (resolver as EchConfigResolver).lookupEchConfig(
                  policy.echFrontHost,
                  revision: policy.revision,
                  cancelSignal: cancelSignal,
                );
              } on Object catch (error) {
                log('ech config lookup failed: ${error.runtimeType}');
                // Keep the original error visible in the report: swallowing
                // it as null collapses every failure mode (endpoint down,
                // no SvcParam, parse error) into the same misleading
                // `no ECH config available` line.
                throw NetworkProbeLayerException(
                  'ECH config lookup failed: ${error.runtimeType}',
                );
              }
            }
          : null,
      echRequest: (uri, address, echConfig) async {
        // ECH transport: the only exit that preserves real SNI encryption
        // (outer SNI cloudflare-ech.com, inner SNI app-api.pixiv.net).
        if (echConfig is! EchConfigResult) {
          throw NetworkProbeLayerException(
            'ECH config has unexpected type ${echConfig.runtimeType}',
          );
        }
        final configBytes = NetworkProbe.requireEchConfigBytes(echConfig);
        final frontAddress =
            echConfig.frontAddresses
                .where(isPublicNetworkAddress)
                .firstOrNull ??
            address;
        return _probeRoute(
          policy: policy,
          purpose: target.purpose,
          routeKind: NetworkRouteKind.ech,
          uri: uri,
          address: frontAddress,
          echConfig: configBytes,
          cancelSignal: cancelSignal,
          label:
              'ECH request (config ${echConfig.echConfig.length}B, '
              'front ${frontAddress.address})',
        );
      },
      httpNoSniRequest: (uri, address) => _probeRoute(
        policy: policy,
        purpose: target.purpose,
        routeKind: NetworkRouteKind.noSni,
        uri: uri,
        address: address,
        cancelSignal: cancelSignal,
        label: 'no-SNI request',
      ),
    );
    if (mounted) {
      setState(() {
        _errors.remove(target.host);
        _finished[target.host] = report.copyWith(environment: environment);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final targets = _targets;
    return SettingsPageScaffold(
      title: context.l10n.networkProbeTitle,
      children: [
        SettingsGroup(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsGroupContent(
                  child: ParfaitButton.primary(
                    expand: true,
                    onPressed: _running ? null : _runAll,
                    icon: _running ? null : UiIcons.play,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_running) ...[
                          const ParfaitSpinner(size: 18, strokeWidth: 2),
                          const SizedBox(width: ParfaitSpacing.sm),
                        ],
                        Text(
                          _running
                              ? context.l10n.networkProbeRunning
                              : context.l10n.networkProbeRun,
                        ),
                      ],
                    ),
                  ),
                ),
                Reveal(
                  child: _finished.isNotEmpty || _errors.isNotEmpty
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: ParfaitSpacing.lg,
                              ),
                              child: ParfaitDivider(thickness: 0.75),
                            ),
                            SettingsGroupContent(
                              child: _NetworkProbeOverviewContent(
                                reports: Map.of(_finished),
                                errors: Map.of(_errors),
                              ),
                            ),
                          ],
                        )
                      : null,
                ),
              ],
            ),
            for (final target in targets)
              SettingsGroupContent(
                child: _NetworkProbeHostContent(
                  host: target.host,
                  report: _finished[target.host],
                  error: _errors[target.host],
                  running: _running,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Summary-first overview (design §9): conclusion counts, the worst host and
/// one actionable suggestion sit inside a grouped settings card.
class NetworkProbeOverview extends StatelessWidget {
  const NetworkProbeOverview({
    super.key,
    required this.reports,
    required this.errors,
  });

  final Map<String, NetworkProbeReport?> reports;
  final Map<String, Object> errors;

  @override
  Widget build(BuildContext context) => SettingsGroup(
    children: [
      SettingsGroupContent(
        child: _NetworkProbeOverviewContent(reports: reports, errors: errors),
      ),
    ],
  );
}

class _NetworkProbeOverviewContent extends ConsumerWidget {
  const _NetworkProbeOverviewContent({
    required this.reports,
    required this.errors,
  });

  final Map<String, NetworkProbeReport?> reports;
  final Map<String, Object> errors;

  /// Worse-first ordering for the counts line and the "worst" pick.
  static int _severity(NetworkProbeConclusion c) => switch (c) {
    NetworkProbeConclusion.ipBlackholed => 7,
    NetworkProbeConclusion.sniBlocked => 6,
    NetworkProbeConclusion.dnsPolluted => 5,
    NetworkProbeConclusion.appLayer => 4,
    NetworkProbeConclusion.inconclusive => 3,
    NetworkProbeConclusion.noSniAvailable => 2,
    NetworkProbeConclusion.echAvailable => 1,
    NetworkProbeConclusion.allReachable => 0,
  };

  static String _adviceKey(NetworkProbeConclusion c) => switch (c) {
    NetworkProbeConclusion.ipBlackholed => 'networkProbeAdviceIpBlackholed',
    NetworkProbeConclusion.sniBlocked => 'networkProbeAdviceSniBlocked',
    NetworkProbeConclusion.dnsPolluted => 'networkProbeAdviceDnsPolluted',
    NetworkProbeConclusion.appLayer => 'networkProbeAdviceAppLayer',
    NetworkProbeConclusion.inconclusive => 'networkProbeAdviceInconclusive',
    NetworkProbeConclusion.noSniAvailable => 'networkProbeAdviceNoSniAvailable',
    NetworkProbeConclusion.echAvailable => 'networkProbeAdviceEchAvailable',
    NetworkProbeConclusion.allReachable => 'networkProbeAdviceAllReachable',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ParfaitTheme.of(context);
    final networkMode = ref.watch(networkModeProvider);
    final dohEnabled = ref.watch(dohEnabledProvider);
    final finished = reports.values.whereType<NetworkProbeReport>().toList();
    final counts = <NetworkProbeConclusion, int>{};
    for (final report in finished) {
      counts[report.conclusion] = (counts[report.conclusion] ?? 0) + 1;
    }
    final ranked = counts.keys.toList()
      ..sort((a, b) => _severity(b).compareTo(_severity(a)));
    final worst = finished.isEmpty
        ? null
        : finished.reduce(
            (a, b) =>
                _severity(a.conclusion) >= _severity(b.conclusion) ? a : b,
          );
    final suggestCompat =
        worst != null &&
        (worst.conclusion == NetworkProbeConclusion.sniBlocked ||
            worst.conclusion == NetworkProbeConclusion.noSniAvailable) &&
        networkMode != NetworkMode.compatPrefer;
    final suggestDoh =
        worst != null &&
        worst.conclusion == NetworkProbeConclusion.dnsPolluted &&
        !dohEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.networkProbeOverview,
          style: theme.typography.titleSmall,
        ),
        const SizedBox(height: ParfaitSpacing.sm),
        Wrap(
          spacing: ParfaitSpacing.sm,
          runSpacing: ParfaitSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final conclusion in ranked)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ConclusionBadge(conclusion: conclusion),
                  Text(
                    ' ×${counts[conclusion]}',
                    style: theme.typography.bodySmall,
                  ),
                ],
              ),
            if (errors.isNotEmpty)
              Text(
                '${context.l10n.networkProbeHostFailed} '
                '×${errors.length}',
                style: theme.typography.bodySmall.copyWith(
                  color: theme.colors.danger,
                ),
              ),
          ],
        ),
        if (worst != null) ...[
          const SizedBox(height: ParfaitSpacing.sm),
          Row(
            children: [
              Flexible(
                child: Text(
                  context.l10n.labelValue(
                    context.l10n.networkProbeWorst,
                    worst.host,
                  ),
                  style: theme.typography.bodySmall,
                ),
              ),
              const SizedBox(width: ParfaitSpacing.sm),
              _ConclusionBadge(conclusion: worst.conclusion),
            ],
          ),
          const SizedBox(height: ParfaitSpacing.xs),
          Text(
            _probeText(context, _adviceKey(worst.conclusion)),
            style: theme.typography.bodySmall,
          ),
          if (suggestCompat || suggestDoh) ...[
            const SizedBox(height: ParfaitSpacing.sm),
            ParfaitButton.tonal(
              icon: AppIcons.network,
              onPressed: () async {
                final saved = await persistSettings(
                  context,
                  () => ref
                      .read(settingsProvider.notifier)
                      .patch(
                        (s) => suggestCompat
                            ? s.copyWith(networkMode: NetworkMode.compatPrefer)
                            : s.copyWith(enableDoh: true),
                      ),
                );
                if (saved && context.mounted) {
                  showAppSnackBar(context, context.l10n.saved);
                }
              },
              child: Text(
                suggestCompat
                    ? context.l10n.networkProbeApplyCompat
                    : context.l10n.networkProbeEnableDoh,
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _NetworkProbeHostContent extends StatelessWidget {
  const _NetworkProbeHostContent({
    required this.host,
    required this.report,
    required this.error,
    required this.running,
  });

  final String host;
  final NetworkProbeReport? report;
  final Object? error;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final body = report;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                host,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (body != null) _ConclusionBadge(conclusion: body.conclusion),
            if (body == null && running)
              const ParfaitSpinner(size: 14, strokeWidth: 2),
          ],
        ),
        const SizedBox(height: ParfaitSpacing.sm),
        if (error != null)
          Text(
            context.l10n.labelValue(
              context.l10n.networkProbeHostFailed,
              '$error',
            ),
            style: theme.typography.bodySmall.copyWith(
              color: theme.colors.danger,
            ),
          )
        else if (body == null)
          Text(
            running
                ? context.l10n.networkProbeRunning
                : context.l10n.networkProbeNotRun,
            style: theme.typography.bodySmall,
          )
        else ...[
          if (body.firstError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: ParfaitSpacing.xs),
              child: Text(
                body.firstError!,
                style: theme.typography.bodySmall.copyWith(
                  color: theme.colors.danger,
                ),
              ),
            ),
          ParfaitAccordion(
            items: [
              ParfaitAccordionItem(
                title: Text(context.l10n.networkProbeDetails),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (body.dnsDisagrees)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: ParfaitSpacing.sm,
                        ),
                        child: Text(
                          context.l10n.networkProbeDnsDiff,
                          style: theme.typography.bodySmall.copyWith(
                            color: theme.colors.networkProbeDnsWarning,
                          ),
                        ),
                      ),
                    for (final step in body.steps)
                      Padding(
                        padding: const EdgeInsets.only(top: ParfaitSpacing.xxs),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            _probeStepLine(context, step),
                            style: theme.typography.bodySmall.copyWith(
                              color: step.ok ? null : theme.colors.danger,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: ParfaitSpacing.sm),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: ParfaitButton.quiet(
                        compact: true,
                        onPressed: () => copyToClipboard(
                          context,
                          body.toCopyableText(),
                          message: context.l10n.networkProbeCopied,
                        ),
                        icon: AppIcons.copy,
                        child: Text(context.l10n.copy),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _ConclusionBadge extends StatelessWidget {
  const _ConclusionBadge({required this.conclusion});

  final NetworkProbeConclusion conclusion;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final (key, tone) = switch (conclusion) {
      NetworkProbeConclusion.allReachable => (
        'networkProbeConclusionAllReachable',
        colors.networkProbeSuccess,
      ),
      NetworkProbeConclusion.dnsPolluted => (
        'networkProbeConclusionDnsPolluted',
        colors.networkProbeWarning,
      ),
      NetworkProbeConclusion.sniBlocked => (
        'networkProbeConclusionSniBlocked',
        colors.networkProbeError,
      ),
      NetworkProbeConclusion.echAvailable => (
        'networkProbeConclusionEchAvailable',
        colors.networkProbeEch,
      ),
      NetworkProbeConclusion.noSniAvailable => (
        'networkProbeConclusionNoSniAvailable',
        colors.networkProbeNoSni,
      ),
      NetworkProbeConclusion.ipBlackholed => (
        'networkProbeConclusionIpBlackholed',
        colors.networkProbeError,
      ),
      NetworkProbeConclusion.appLayer => (
        'networkProbeConclusionAppLayer',
        colors.networkProbeWarning,
      ),
      NetworkProbeConclusion.inconclusive => (
        'networkProbeConclusionInconclusive',
        colors.networkProbeNeutral,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.sm,
        vertical: ParfaitSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: tone.background,
        borderRadius: ParfaitShape.chip,
      ),
      child: Text(
        _probeText(context, key),
        style: theme.typography.bodySmall.copyWith(
          color: tone.foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

final class _ProbeCancelSignal implements NetworkCancelSignal {
  final _completer = Completer<void>();

  @override
  bool get isCancelled => _completer.isCompleted;

  @override
  Future<void> get whenCancel => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}
