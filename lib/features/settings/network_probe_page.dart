import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import '../../app/ui/ui.dart';

import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../core/network/compat/network_contracts.dart' hide NetworkMode;
import '../../core/network/compat/network_policy.dart';
import '../../core/network/compat/network_probe.dart';
import '../../core/network/compat/network_providers.dart';
import '../../core/network/compat/secure_resolver.dart';
import '../../app/theme/func_tokens.dart';
import '../../core/network/pixiv_client_identity.dart';
import '../../core/settings/app_settings.dart' show NetworkMode;
import '../../core/settings/settings_controller.dart';
import '../../core/log.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';
import 'settings_helpers.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/clipboard.dart';
import '../../app/layout/content_widths.dart';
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
  const NetworkProbePage({super.key});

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

  NetworkAccessPolicy get _policy => ref.read(networkAccessPolicyProvider);

  Future<NetworkProbeEnvironment> _probeEnvironment() async {
    // Read providers before the await: the page may be gone afterwards.
    final policy = _policy;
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
    setState(() {
      _running = true;
      _finished.clear();
      _errors.clear();
    });
    try {
      final environment = await _probeEnvironment();
      await Future.wait([
        for (final target in _targets)
          _runOne(target, environment).catchError((Object error) {
            log('probe ${target.host} failed: $error');
            if (mounted) {
              setState(() => _errors[target.host] = error);
            }
          }),
      ]);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _runOne(
    ({String host, PixivDestinationPurpose purpose}) target,
    NetworkProbeEnvironment environment,
  ) async {
    final resolver = _policy.resolver;
    final report = await NetworkProbe.run(
      host: target.host,
      purpose: target.purpose,
      registry: _policy.registry,
      dohResolver: resolver,
      revision: _policy.revision,
      timeoutPerLayer: const Duration(seconds: 8),
      // The probe's minimal HTTP layer must exercise the same Rust/rhttp
      // transport as production. Use an explicit direct route here so this
      // baseline layer does not recursively invoke the policy ladder.
      minimalRequest: (uri) async {
        final route = NetworkRoute.direct(_policy.revision);
        final request = http.Request('GET', uri)..followRedirects = false;
        final response = await _policy
            .clientFor(target.purpose, route, target.host)
            .send(request);
        await response.stream.drain<void>();
        return HttpProbeResponse(response.statusCode);
      },
      echConfigLookup: resolver is EchConfigResolver
          ? () async {
              try {
                return await (resolver as EchConfigResolver).lookupEchConfig(
                  _policy.echFrontHost,
                  revision: _policy.revision,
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
        //
        // The config and the connect address BOTH come from the lookup
        // result carried through this callback — never from shared state.
        // An earlier version read them from an instance field written by
        // four concurrently running host probes (a race) and silently fell
        // back to an empty config list when the cast failed, which made this
        // layer report `ok` for a plain-TLS connection that never used ECH
        // at all. A wrong type is now a hard failure.
        if (echConfig is! EchConfigResult) {
          throw NetworkProbeLayerException(
            'ECH config has unexpected type ${echConfig.runtimeType}',
          );
        }
        final configBytes = NetworkProbe.requireEchConfigBytes(echConfig);
        // The connect target MUST be the ECH front's anycast IP (ipv4hint
        // from its HTTPS RR), NOT the target host's answer: mainland answers
        // for the target are polluted and the handshake would go nowhere.
        final frontAddress =
            echConfig.frontAddresses
                .where(isPublicNetworkAddress)
                .firstOrNull ??
            address;
        final route = NetworkRoute.ech(
          _policy.revision,
          frontAddress,
          configBytes,
        );
        final client = _policy.clientFor(target.purpose, route, target.host);
        try {
          final response = await client
              .get(uri)
              .timeout(const Duration(seconds: 8));
          return HttpProbeResponse(response.statusCode);
        } on Object catch (error) {
          // Surface the transport error verbatim plus the config size so a
          // probe run pinpoints ECH config/parse/negotiation failures.
          throw NetworkProbeLayerException(
            'ECH request failed (config ${echConfig.echConfig.length}B, '
            'front ${frontAddress.address}): $error',
          );
        }
      },
      noSniHandshake: (address, _) async {
        // Empty-SNI handshake requires a rustls client with sni=false;
        // implemented via the policy's rhttp transport (a GET to the probe
        // path with the noSni tier). This is the probe page asking "does
        // empty SNI work on this host".
        final route = NetworkRoute.noSni(_policy.revision, address);
        final client = _policy.clientFor(target.purpose, route, target.host);
        try {
          await client
              .get(Uri.parse('https://${target.host}${NetworkProbe.probePath}'))
              .timeout(const Duration(seconds: 8));
        } finally {
          // Pooled client: do not close here (owned by the policy).
        }
      },
      httpNoSniRequest: (uri, address) async {
        final route = NetworkRoute.noSni(_policy.revision, address);
        final client = _policy.clientFor(target.purpose, route, target.host);
        try {
          final response = await client
              .get(uri)
              .timeout(const Duration(seconds: 8));
          return HttpProbeResponse(response.statusCode);
        } on Object catch (error) {
          throw NetworkProbeLayerException('no-SNI request failed: $error');
        }
      },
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
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: ContentWidths.settings,
        title: Text(context.l10n.networkProbeTitle),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.all(ParfaitSpacing.lg),
          children: [
            ParfaitButton.primary(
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
            const SizedBox(height: ParfaitSpacing.lg),
            if (_finished.isNotEmpty || _errors.isNotEmpty)
              NetworkProbeOverview(reports: _finished, errors: _errors),
            for (final target in _targets)
              NetworkProbeHostPanel(
                host: target.host,
                report: _finished[target.host],
                error: _errors[target.host],
                running: _running,
              ),
          ],
        ),
      ),
    );
  }
}

/// Summary-first overview (design §9): conclusion counts, the worst host and
/// one actionable suggestion sit above the per-host detail cards.
class NetworkProbeOverview extends ConsumerWidget {
  const NetworkProbeOverview({
    super.key,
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
    return Padding(
      padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
      child: ParfaitSurface(
        color: SurfaceScope.resolveSurface(context, level: SurfaceLevel.group),
        borderRadius: ParfaitShape.card,
        padding: const EdgeInsets.all(ParfaitSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.networkProbeOverview,
              style: theme.typography.titleSmall,
            ),
            const SizedBox(height: ParfaitSpacing.sm),
            Wrap(
              spacing: 8,
              runSpacing: 6,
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
                                ? s.copyWith(
                                    networkMode: NetworkMode.compatPrefer,
                                  )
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
        ),
      ),
    );
  }
}

class NetworkProbeHostPanel extends StatelessWidget {
  const NetworkProbeHostPanel({
    super.key,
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
    return Padding(
      padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
      child: ParfaitSurface(
        color: SurfaceScope.resolveSurface(context, level: SurfaceLevel.group),
        borderRadius: ParfaitShape.card,
        padding: const EdgeInsets.all(ParfaitSpacing.lg),
        child: Column(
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
                                color: FuncTokens.networkProbeDnsWarning,
                              ),
                            ),
                          ),
                        for (final step in body.steps)
                          Padding(
                            padding: const EdgeInsets.only(
                              top: ParfaitSpacing.xxs,
                            ),
                            child: Align(
                              alignment: Alignment.centerLeft,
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
                          alignment: Alignment.centerRight,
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
        ),
      ),
    );
  }
}

class _ConclusionBadge extends StatelessWidget {
  const _ConclusionBadge({required this.conclusion});

  final NetworkProbeConclusion conclusion;

  @override
  Widget build(BuildContext context) {
    final (key, color) = switch (conclusion) {
      NetworkProbeConclusion.allReachable => (
        'networkProbeConclusionAllReachable',
        FuncTokens.networkProbeSuccess,
      ),
      NetworkProbeConclusion.dnsPolluted => (
        'networkProbeConclusionDnsPolluted',
        FuncTokens.networkProbeWarning,
      ),
      NetworkProbeConclusion.sniBlocked => (
        'networkProbeConclusionSniBlocked',
        FuncTokens.networkProbeError,
      ),
      NetworkProbeConclusion.echAvailable => (
        'networkProbeConclusionEchAvailable',
        FuncTokens.networkProbeEch,
      ),
      NetworkProbeConclusion.noSniAvailable => (
        'networkProbeConclusionNoSniAvailable',
        FuncTokens.networkProbeNoSni,
      ),
      NetworkProbeConclusion.ipBlackholed => (
        'networkProbeConclusionIpBlackholed',
        FuncTokens.networkProbeError,
      ),
      NetworkProbeConclusion.appLayer => (
        'networkProbeConclusionAppLayer',
        FuncTokens.networkProbeWarning,
      ),
      NetworkProbeConclusion.inconclusive => (
        'networkProbeConclusionInconclusive',
        FuncTokens.networkProbeNeutral,
      ),
    };
    final resolvedColor = color;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.sm,
        vertical: ParfaitSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: resolvedColor,
        borderRadius: FuncShape.control,
      ),
      child: Text(
        _probeText(context, key),
        style: ParfaitTheme.of(context).typography.bodySmall.copyWith(
          color: FuncTokens.white,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
