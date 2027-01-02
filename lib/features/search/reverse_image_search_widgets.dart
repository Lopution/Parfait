part of 'reverse_image_search_page.dart';

/// Persistent reverse-image task context (thumbnail, engine selector, phase)
/// docked under the AppBar across every phase that carries an image.
class _TaskHeader extends StatelessWidget {
  const _TaskHeader({
    super.key,
    required this.state,
    required this.input,
    required this.fullWidth,
    required this.engineSwitchable,
    required this.onSelectEngine,
  });

  final ReverseImageFlowState state;

  /// Thumbnail/info source — `state.input` while held, the last held input
  /// after a terminal release.
  final ReverseImageInputInfo? input;
  final bool fullWidth;
  final bool engineSwitchable;
  final ValueChanged<ReverseImageEngine> onSelectEngine;

  String _phaseLabel(BuildContext context) {
    final l10n = context.l10n;
    return switch (state.status) {
      ReverseImageFlowStatus.ready => l10n.searchReverseReady,
      ReverseImageFlowStatus.searching => l10n.searchReverseSearching,
      ReverseImageFlowStatus.failure => l10n.searchReverseFailed,
      ReverseImageFlowStatus.success =>
        state.webView != null || state.webUpload != null
            ? l10n.searchReverseDone
            : l10n.searchReverseNoResults,
      ReverseImageFlowStatus.idle ||
      ReverseImageFlowStatus.picking ||
      ReverseImageFlowStatus.preparing ||
      ReverseImageFlowStatus.canceled => '',
    };
  }

  Widget _phaseIndicator(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final style = theme.typography.titleSmall;
    final Widget? icon = switch (state.status) {
      ReverseImageFlowStatus.searching => const ParfaitSpinner(
        size: 14,
        strokeWidth: 2,
      ),
      ReverseImageFlowStatus.failure => Icon(
        UiIcons.errorOutline,
        size: 16,
        color: theme.colors.danger,
      ),
      ReverseImageFlowStatus.success => Icon(
        UiIcons.checkCircle,
        size: 16,
        color: theme.colors.accentGraphic,
      ),
      _ => null,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          SizedBox.square(
            dimension: ParfaitSpacing.lg,
            child: Center(child: icon),
          ),
          const SizedBox(width: ParfaitSpacing.xs),
        ],
        Flexible(child: Text(_phaseLabel(context), style: style)),
      ],
    );
  }

  Widget _engineSelector(BuildContext context) {
    final spec = ReverseImageEngineSpecs.all[state.engine]!;
    final failed = state.engineFailures.containsKey(state.engine);
    final input = state.input;
    final labelWidth = LabelFit.maxWidth(
      context,
      [for (final s in ReverseImageEngineSpecs.all.values) s.displayName],
      ParfaitTheme.typographyOf(context).labelMedium
          .copyWith(fontWeight: FontWeight.w500),
    );
    Widget chip({VoidCallback? onTap, String? tooltip}) => ParfaitChip(
      avatar: failed ? const Icon(UiIcons.errorOutline, size: 16) : null,
      label: ConstrainedBox(
        constraints: BoxConstraints(minWidth: labelWidth),
        child: Text(spec.displayName, textAlign: TextAlign.center),
      ),
      trailing: onTap == null
          ? const SizedBox.square(dimension: ParfaitSpacing.lg)
          : const Icon(UiIcons.dropdown, size: 16),
      tooltip: tooltip,
      onTap: onTap,
    );
    if (!engineSwitchable) return chip();
    return AppMenuButton<ReverseImageEngine>(
      onSelected: (_, engine) => onSelectEngine(engine),
      entries: [
        for (final s in ReverseImageEngineSpecs.all.values)
          AppMenuEntry(
            value: s.engine,
            label: s.displayName,
            icon: state.engineFailures.containsKey(s.engine)
                ? UiIcons.errorOutline
                : null,
            enabled: input == null || s.supportsInput(input),
            checked: s.engine == state.engine,
          ),
      ],
      anchorBuilder: (context, toggle) =>
          chip(tooltip: context.l10n.searchReverseEngineSwitch, onTap: toggle),
    );
  }

  @override
  Widget build(BuildContext context) {
    final input = this.input;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final inner = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.lg,
        vertical: ParfaitSpacing.sm,
      ),
      child: Row(
        children: [
          ClipRSuperellipse(
            borderRadius: ParfaitShape.cover,
            child: SizedBox.square(
              dimension: 44,
              child: input == null
                  ? Icon(AppIcons.illust, color: colors.textSecondary)
                  : Image.file(
                      File(input.path),
                      fit: BoxFit.cover,
                      cacheWidth: 128,
                      errorBuilder: (_, _, _) => Icon(
                        AppIcons.illustBroken,
                        color: colors.textSecondary,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: ParfaitSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _phaseIndicator(context),
                if (input != null)
                  Text(
                    '${input.width} × ${input.height} · ${formatByteSize(input.sizeBytes)}',
                    style: theme.typography.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: ParfaitSpacing.sm),
          _engineSelector(context),
        ],
      ),
    );
    return ColoredBox(
      color: colors.surfaces.group,
      child: fullWidth
          ? inner
          : ContentWidthCap(maxWidth: ContentWidths.form, child: inner),
    );
  }
}

/// Preview that shapes its box to the image's DECODED aspect ratio.
///
/// `ReverseImageInputInfo.width/height` come from the raw file header —
/// JPEG SOF records the stored pixels and ignores EXIF orientation, so a
/// portrait photo kept as rotated landscape pixels produced a landscape
/// AspectRatio box with letterboxed bars. Listening to the image stream
/// yields the post-EXIF dimensions the engine and the user actually see.
class _AdaptiveImagePreview extends StatelessWidget {
  const _AdaptiveImagePreview({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    // Loose constraints: Image sizes itself to the decoded (EXIF-aware)
    // intrinsic dimensions, clamped only by the height bound — the frame
    // hugs the image with no letterboxing. The earlier probe-listener
    // approach raced the image cache (a synchronous hit left the fallback
    // 4:3 box forever) and decoded the file twice.
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          cacheWidth: 1024,
          errorBuilder: (context, error, stackTrace) =>
              const Center(child: Icon(AppIcons.illustBroken, size: 56)),
        ),
      ),
    );
  }
}

/// Shared adapter around [ReverseImageNavigationPolicy]: returns true when
/// the link was consumed (routed in-app, handed to the external launcher, or
/// rejected) and the webview must not navigate.
bool _applyNavigationAction(
  BuildContext context,
  ReverseImageNavigationAction action,
  String rawUrl,
  Future<void> Function(Uri uri) onOpenExternal,
) {
  switch (action) {
    case ReverseImageNavigationAction.navigate:
      return false;
    case ReverseImageNavigationAction.openIllust:
      final id = switch (IntentRouter.route(Uri.parse(rawUrl))) {
        IllustRoute(:final illustId) => illustId,
        _ => null,
      };
      if (id != null) {
        unawaited(openIllust(context, id));
      } else {
        unawaited(onOpenExternal(Uri.parse(rawUrl)));
      }
      return true;
    case ReverseImageNavigationAction.openUser:
      final id = switch (IntentRouter.route(Uri.parse(rawUrl))) {
        UserRoute(:final userId) => userId,
        _ => null,
      };
      if (id != null) {
        unawaited(openUser(context, id));
      } else {
        unawaited(onOpenExternal(Uri.parse(rawUrl)));
      }
      return true;
    case ReverseImageNavigationAction.openExternal:
      final uri = Uri.tryParse(rawUrl);
      if (uri != null) unawaited(onOpenExternal(uri));
      return true;
    case ReverseImageNavigationAction.reject:
      return true;
  }
}

/// Controlled SauceNAO result WebView (D1): navigates freely inside
/// saucenao.com, routes Pixiv links into the app (detail / user pages),
/// sends every other HTTPS link to the external launcher and rejects
/// non-HTTPS navigation. Errors stay visible; the WebView never renders
/// into an empty-looking success.
class _ControlledSauceNaoWebView extends StatefulWidget {
  const _ControlledSauceNaoWebView({
    required this.caps,
    required this.webView,
    required this.spec,
    required this.onOpenExternal,
  });

  final PlatformCaps caps;
  final ReverseImageSearchWebView webView;
  final ReverseImageEngineSpec spec;
  final Future<void> Function(Uri uri) onOpenExternal;

  @override
  State<_ControlledSauceNaoWebView> createState() =>
      _ControlledSauceNaoWebViewState();
}

class _ControlledSauceNaoWebViewState
    extends State<_ControlledSauceNaoWebView> {
  late final _guard = WebNavigationGuard(
    widget.caps,
    (raw) => _applyNavigationAction(
      context,
      widget.spec.navigationPolicy.decide(Uri.tryParse(raw)),
      raw,
      widget.onOpenExternal,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final result = widget.webView;
    if (!widget.caps.supportsInAppWebView) {
      final externalUri =
          result.resultUrl ??
          Uri.parse(
            widget.spec.resultBaseUrl ??
                SauceNaoWebViewProvider.defaultEndpoint,
          );
      if (result.resultUrl == null && result.html != null) {
        return ReverseImageHtmlResultsView(
          spec: widget.spec,
          html: result.html!,
          fallbackUri: externalUri,
          onOpenExternal: widget.onOpenExternal,
        );
      }
      return _ExternalWebFallback(
        message: context.l10n.searchReverseDone,
        buttonLabel: context.l10n.openInBrowser,
        onOpen: () => widget.onOpenExternal(externalUri),
      );
    }
    return _GuardedWebView(
      guard: _guard,
      initialUrlRequest: result.resultUrl != null
          ? URLRequest(url: WebUri.uri(result.resultUrl!))
          : null,
      initialData: result.html != null
          ? InAppWebViewInitialData(
              data: result.html!,
              baseUrl: WebUri(
                widget.spec.resultBaseUrl ??
                    SauceNaoWebViewProvider.defaultEndpoint,
              ),
            )
          : null,
    );
  }
}

/// Engine upload page for Cloudflare-fronted engines (Ascii2D, TinEye). The
/// image was already armed to the next file chooser by the controller — the
/// site still needs the user's own tap on its upload control to open it.
/// On desktop ([ReverseImageSearchWebUpload.armedUri] == null) the chooser
/// cannot be intercepted, so the banner tells the user to pick the file in
/// the page's own picker.
class _UploadInAppWebView extends StatefulWidget {
  const _UploadInAppWebView({
    required this.caps,
    required this.upload,
    required this.policy,
    required this.onOpenExternal,
  });

  final PlatformCaps caps;
  final ReverseImageSearchWebUpload upload;
  final ReverseImageNavigationPolicy policy;
  final Future<void> Function(Uri uri) onOpenExternal;

  @override
  State<_UploadInAppWebView> createState() => _UploadInAppWebViewState();
}

class _UploadInAppWebViewState extends State<_UploadInAppWebView> {
  bool _showUploadHint = true;
  late var _guard = _buildGuard();

  WebNavigationGuard _buildGuard() => WebNavigationGuard(
    widget.caps,
    (raw) => _applyNavigationAction(
      context,
      widget.policy.decide(Uri.tryParse(raw)),
      raw,
      widget.onOpenExternal,
    ),
    allowContentAccess: widget.upload.armedUri != null,
  );

  @override
  void didUpdateWidget(covariant _UploadInAppWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final prev = oldWidget.upload, next = widget.upload;
    if (oldWidget.caps != widget.caps ||
        (prev.armedUri != null) != (next.armedUri != null)) {
      _guard = _buildGuard();
    }
    if (prev.uploadPageUrl != next.uploadPageUrl ||
        prev.imagePath != next.imagePath) {
      _showUploadHint = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.caps.supportsInAppWebView) {
      return _ExternalWebFallback(
        message: context.l10n.searchReverseUploadPickHint,
        buttonLabel: context.l10n.searchReverseOpenInBrowser,
        onOpen: () => widget.onOpenExternal(widget.upload.uploadPageUrl),
      );
    }
    return Column(
      children: [
        Reveal(
          child: !_showUploadHint
              ? null
              : ParfaitInlineBanner(
                  leading: const Icon(AppIcons.fileImport),
                  content: Text(
                    widget.upload.armedUri == null
                        ? context.l10n.searchReverseUploadPickHint
                        : context.l10n.searchReverseUploadTapHint,
                  ),
                  actions: [
                    ParfaitButton.iconCircle(
                      tooltip: context.l10n.closeButtonTooltip,
                      onPressed: () => setState(() => _showUploadHint = false),
                      icon: UiIcons.close,
                    ),
                  ],
                ),
        ),
        Expanded(
          child: _GuardedWebView(
            guard: _guard,
            initialUrlRequest: URLRequest(
              url: WebUri.uri(widget.upload.uploadPageUrl),
            ),
          ),
        ),
      ],
    );
  }
}

class _GuardedWebView extends StatefulWidget {
  const _GuardedWebView({
    required this.guard,
    this.initialUrlRequest,
    this.initialData,
  });

  final WebNavigationGuard guard;
  final URLRequest? initialUrlRequest;
  final InAppWebViewInitialData? initialData;

  @override
  State<_GuardedWebView> createState() => _GuardedWebViewState();
}

class _GuardedWebViewState extends State<_GuardedWebView> {
  final _back = WebViewBackController();
  double? _progress;
  String? _error;

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _webViewErrorBody(context, _error!);
    if (DevWebViewEnvironmentHolder.isUnavailableInDevWindows()) {
      return _webViewErrorBody(
        context,
        '${DevWebViewEnvironmentHolder.initError ?? 'Dev WebView2 environment unavailable'}',
      );
    }
    final g = widget.guard;
    final p = _progress;
    return webViewPopScope(
      back: _back,
      child: Stack(
        children: [
          InAppWebView(
            webViewEnvironment: DevWebViewEnvironmentHolder.resolveForWebView(),
            initialUrlRequest: widget.initialUrlRequest,
            initialData: widget.initialData,
            initialSettings: g.settings,
            onWebViewCreated: _back.attach,
            shouldOverrideUrlLoading: g.shouldOverrideUrlLoading,
            onLoadStart: g.onLoadStart,
            onLoadStop: (_, _) => unawaited(_back.sync()),
            onUpdateVisitedHistory: (controller, url, _) {
              if (!g.beforeLoad) g.stopAsStarted(controller, url);
              unawaited(_back.sync());
            },
            onProgressChanged: (_, v) {
              if (mounted) setState(() => _progress = v / 100.0);
            },
            onReceivedError: (_, request, error) {
              if (mounted && request.isForMainFrame != false) {
                setState(() => _error = '${error.type}: ${error.description}');
              }
            },
          ),
          if (p != null && p < 1.0) ParfaitProgressBar(value: p, height: 2),
        ],
      ),
    );
  }
}

/// Fallback body shown when the platform has no embedded WebView (Linux),
/// directing the user to complete or view the engine step in the system browser.
class _ExternalWebFallback extends StatelessWidget {
  const _ExternalWebFallback({
    required this.message,
    required this.buttonLabel,
    required this.onOpen,
  });

  final String message;
  final String buttonLabel;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(ParfaitSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            AppIcons.externalLink,
            size: 48,
            color: ParfaitTheme.of(context).colors.textSecondary,
          ),
          const SizedBox(height: ParfaitSpacing.md),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: ParfaitSpacing.lg),
          ParfaitButton.primary(
            onPressed: onOpen,
            icon: AppIcons.externalLink,
            child: Text(buttonLabel),
          ),
        ],
      ),
    ),
  );
}

/// The three embedded WebViews share one failure surface: a localized
/// headline, the network category (a main-frame error is always a
/// connectivity failure); the engine-reported detail goes to the crash
/// log.
Widget _webViewErrorBody(BuildContext context, String error) => Center(
  child: Padding(
    padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xl),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(UiIcons.errorOutline, size: 56),
        const SizedBox(height: ParfaitSpacing.md),
        Text(
          context.l10n.searchReversePageLoadFailed,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: ParfaitSpacing.sm),
        Text(
          errorCategoryText(context, ErrorCategory.network),
          style: ParfaitTheme.of(context).typography.bodySmall,
          textAlign: TextAlign.center,
        ),
        FailureReport(
          action: context.l10n.searchReversePageLoadFailed,
          error: error,
        ),
      ],
    ),
  ),
);
