import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/content_widths.dart';
import '../../app/layout/form_factor.dart';
import '../../app/motion/reveal.dart';
import '../../app/person_avatar.dart';
import '../../app/pixiv_image.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../core/platform/platform_caps.dart';
import '../../core/reverse_image/desktop_image_input.dart';
import '../../core/auth/account_store.dart';
import '../../core/profile/profile_edit_controller.dart';
import '../../core/profile/profile_edit_models.dart';
import '../../core/profile/profile_edit_repository.dart';
import '../../core/profile/profile_edit_store_bridge.dart';
import '../../core/profile/profile_image.dart';
import '../../core/reverse_image/reverse_image_platform.dart';
import '../../core/user/user_store.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// The current-account beta56 profile editor. The repository is injectable so
/// the form and ownership contract can be tested without changing a live
/// account; production uses the in-app profile transport selected by the
/// repository (the form never opens a separate web editor).
class ProfileEditPage extends ConsumerStatefulWidget {
  const ProfileEditPage({
    super.key,
    required this.userId,
    this.repository,
    this.imagePlatform,
    this.session,
  });

  final int userId;
  final ProfileEditRepository? repository;
  final ReverseImageInputPlatform? imagePlatform;

  /// Pre-built editing session (tests). When provided, account hydration is
  /// skipped and the editor renders from this session's provider directly.
  final ProfileEditSession? session;

  @override
  ConsumerState<ProfileEditPage> createState() => _ProfileEditPageState();
}

class _ProfileEditPageState extends ConsumerState<ProfileEditPage> {
  final _bodyKey = GlobalKey<_ProfileEditBodyState>();
  ProfileEditSession? _session;
  ProviderSubscription<AsyncValue<AccountState>>? _accountSubscription;
  ProviderSubscription<ProfileEditState>? _editSubscription;
  Object? _initializationError;

  /// A picked image is being copied and read. Saving now would send the
  /// form without it.
  bool _preparingImage = false;

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    if (_session != null) return;
    _accountSubscription = ref.listenManual<AsyncValue<AccountState>>(
      accountStoreProvider,
      (_, _) => _session == null
          ? null
          : ref
                .read(profileEditControllerProvider(_session!).notifier)
                .checkOwner(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_initialize());
    });
  }

  @override
  void dispose() {
    _accountSubscription?.close();
    _editSubscription?.close();
    super.dispose();
  }

  void _retryInitialize() {
    setState(() => _initializationError = null);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      final accountState = await ref.read(accountStoreProvider.future);
      final account = accountState.usableCurrent;
      if (account == null || account.userId != widget.userId) {
        throw const ProfileEditCommitException(
          'the current account does not own this profile',
        );
      }
      if (!mounted) return;
      final session = ProfileEditSession(
        repository:
            widget.repository ?? ref.read(profileEditRepositoryProvider),
        owner: _readOwner(),
        readOwner: _readOwner,
        userId: widget.userId,
        onConfirmed: (confirmed) => ProfileEditStoreCommitter(
          accountStore: ref.read(accountStoreProvider.notifier),
          userStore: ref.read(userStoreProvider.notifier),
        ).commit(confirmed),
      );
      setState(() => _session = session);
      // Keep the auto-dispose controller alive across the gap between this
      // imperative read and the rebuild's ref.watch: created with zero
      // listeners, the notifier would be collected while load() is suspended,
      // and the fresh notifier the watch then creates never gets load()
      // called — the page stays on the loading spinner forever.
      _editSubscription = ref.listenManual(
        profileEditControllerProvider(session),
        (_, _) {},
      );
      unawaited(
        ref.read(profileEditControllerProvider(session).notifier).load(),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _initializationError = error);
    }
  }

  ProfileEditOwner _readOwner() {
    final state = ref.read(accountStoreProvider).asData?.value;
    return ProfileEditOwner(accountId: state?.usableCurrent?.id ?? '');
  }

  Future<void> _attemptPop() async {
    final session = _session;
    if (!mounted || session == null) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    // A clean draft has nothing to lose: leaving directly matches the
    // PopScope's own canPop:true path for the system back gesture.
    if (!ref.read(profileEditControllerProvider(session)).hasUnsavedChanges) {
      Navigator.of(context).pop();
      return;
    }
    final controller = ref.read(
      profileEditControllerProvider(session).notifier,
    );
    final leave = await showAppConfirmDialog(
      context,
      title: context.l10n.profileEditLeaveTitle,
      content: context.l10n.profileEditLeaveDetail,
      confirmLabel: context.l10n.profileEditLeaveConfirm,
    );
    if (leave && mounted) {
      await controller.cancel();
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final state = session == null
        ? null
        : ref.watch(profileEditControllerProvider(session));
    final hasUnsaved = state?.hasUnsavedChanges ?? false;
    final draft = state?.draft;
    final editingEnabled = _isProfileEditable(state);
    final isSubmitting = state?.status == ProfileEditStatus.submitting;
    final suppressBack =
        DesktopCommandBarScope.isActiveOf(context) &&
        !EmbeddedHeaderScope.isActiveOf(context);
    return PopScope(
      canPop: !hasUnsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_attemptPop());
      },
      child: ParfaitScaffold(
        appBar: AppTopBar(
          contentWidth: ContentWidths.form,
          title: Text(context.l10n.profileEditTitle),
          automaticallyImplyLeading: false,
          leading: suppressBack
              ? null
              : ParfaitBackButton(
                  tooltip: context.l10n.backButtonTooltip,
                  onPressed: _attemptPop,
                ),
        ),
        body: ContentWidthCap(
          maxWidth: ContentWidths.form,
          child: session == null
              ? _initializationError == null
                    ? const FeedLoading()
                    : FeedError(
                        title: context.l10n.profileEditLoadFailed,
                        error: _initializationError,
                        retryLabel: context.l10n.retry,
                        onRetry: _retryInitialize,
                      )
              : _ProfileEditBody(
                  key: _bodyKey,
                  session: session,
                  preparingImage: _preparingImage,
                  onPreparingImage: (preparing) =>
                      setState(() => _preparingImage = preparing),
                  imagePlatform:
                      widget.imagePlatform ??
                      (PlatformCaps.fromTargetPlatform(
                            FormFactor.targetPlatformOf(context),
                          ).isAndroid
                          ? MethodChannelReverseImageInputPlatform()
                          : const DesktopReverseImageInputPlatform()),
                ),
        ),
        bottomNavigationBar: draft == null
            ? null
            : SafeArea(
                child: ContentWidthCap(
                  maxWidth: ContentWidths.form,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      ParfaitSpacing.lg,
                      ParfaitSpacing.sm,
                      ParfaitSpacing.lg,
                      ParfaitSpacing.lg,
                    ),
                    child: ParfaitButton.primary(
                      expand: true,
                      loading: isSubmitting,
                      icon: AppIcons.save,
                      onPressed: editingEnabled && !_preparingImage
                          ? () {
                              if (_bodyKey.currentState case final body?) {
                                unawaited(body._submit());
                              }
                            }
                          : null,
                      child: Text(context.l10n.profileEditSave),
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _ProfileEditBody extends ConsumerStatefulWidget {
  const _ProfileEditBody({
    super.key,
    required this.session,
    required this.imagePlatform,
    required this.preparingImage,
    required this.onPreparingImage,
  });

  final ProfileEditSession session;
  final ReverseImageInputPlatform imagePlatform;
  final bool preparingImage;
  final ValueChanged<bool> onPreparingImage;

  @override
  ConsumerState<_ProfileEditBody> createState() => _ProfileEditBodyState();
}

class _ProfileEditBodyState extends ConsumerState<_ProfileEditBody> {
  final _bannerKey = GlobalKey();
  final _fields = {
    for (final f in ProfileField.values)
      f: (
        key: GlobalKey(),
        focus: f.isText ? FocusNode() : null,
        controller: f.isText ? TextEditingController() : null,
      ),
  };
  bool _textInitialized = false;
  bool _pickingImage = false;

  ProfileEditController get _controller =>
      ref.read(profileEditControllerProvider(widget.session).notifier);

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      profileEditControllerProvider(
        widget.session,
      ).select((state) => state.draft),
      (_, draft) => _syncText(draft),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    for (final f in _fields.values) {
      f.controller?.dispose();
      f.focus?.dispose();
    }
    super.dispose();
  }

  void _syncText(ProfileDraft? draft) {
    if (_textInitialized || draft == null) return;
    _fields[ProfileField.displayName]!.controller!.text =
        draft.values.displayName;
    _fields[ProfileField.comment]!.controller!.text = draft.values.comment;
    _fields[ProfileField.webpage]!.controller!.text = draft.values.webpage;
    _textInitialized = true;
  }

  Future<void> _pickImage(ProfileField field) async {
    if (_pickingImage || widget.preparingImage) return;
    _pickingImage = true;
    ProfileImageSelection? selection;
    widget.onPreparingImage(true);
    try {
      final reference = await widget.imagePlatform.pickImage();
      if (!mounted || reference == null) return;
      selection = await ProfileImagePreprocessor.prepare(
        platform: widget.imagePlatform,
        reference: reference,
      );
      await _controller.selectImage(field, selection);
    } on Object catch (error) {
      if (selection != null) await selection.dispose();
      if (!mounted) return;
      showErrorSnackBar(
        context,
        action: context.l10n.profileEditChooseImage,
        error: error,
      );
    } finally {
      _pickingImage = false;
      if (mounted) widget.onPreparingImage(false);
    }
  }

  Future<void> _submit() async {
    await _controller.submit();
    if (!mounted) return;
    final state = ref.read(profileEditControllerProvider(widget.session));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealError(state);
    });
  }

  String _failureText(BuildContext context, ProfileEditFailure failure) {
    final l10n = context.l10n;
    return switch (failure.code) {
      ProfileEditFailureCode.unavailable => l10n.profileEditUnavailable,
      ProfileEditFailureCode.noChanges => l10n.profileEditNoChanges,
      ProfileEditFailureCode.staleOwner => l10n.errorUnauthorized,
      _ => l10n.profileEditSaveFailed,
    };
  }

  void _revealError(ProfileEditState state) {
    final focused = focusFirstFormError(context, [
      for (final f in ProfileField.values)
        (
          key: _fields[f]!.key,
          focusNode: _fields[f]!.focus,
          error: state.fieldErrors[f],
        ),
    ]);
    if (!focused && state.failure != null) {
      unawaited(
        revealFormError(
          context,
          key: _bannerKey,
          announcement: _failureText(context, state.failure!),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(profileEditControllerProvider(widget.session));
    final draft = state.draft;
    if (draft == null) return _buildStatusBody(context, state);
    final capabilities = draft.capabilities;
    final editingEnabled = _isProfileEditable(state);
    final l10n = context.l10n;
    Widget notice(
      IconData icon,
      String text, [
      PromptKind kind = PromptKind.info,
    ]) => Padding(
      padding: const EdgeInsets.only(bottom: ParfaitSpacing.md),
      child: ParfaitInlineBanner(
        kind: kind,
        leading: Icon(icon),
        content: Text(text),
      ),
    );
    Widget field(
      ProfileField id,
      String labelKey, {
      int? minLines,
      int? maxLines = 1,
      int? maxLength,
      TextInputType? keyboardType,
    }) {
      final supported = capabilities.supports(id);
      final entry = _fields[id]!;
      return ParfaitTextField(
        key: entry.key,
        focusNode: entry.focus,
        controller: entry.controller,
        enabled: editingEnabled && supported,
        minLines: minLines,
        maxLines: maxLines,
        maxLength: maxLength,
        keyboardType: keyboardType,
        labelText: l10nLookup(l10n, labelKey),
        errorText: state.fieldErrors[id],
        helperText: supported ? null : l10n.profileEditFieldUnsupported,
        onChanged: (value) => _controller.updateText(id, value),
      );
    }

    Widget imageField(
      ProfileField id,
      String title,
      String? url,
      ProfileImageSelection? selection,
    ) => _ImageField(
      key: _fields[id]!.key,
      title: title,
      currentUrl: url,
      selection: selection,
      avatar: id == ProfileField.avatar,
      enabled:
          editingEnabled && !widget.preparingImage && capabilities.supports(id),
      unsupported: !capabilities.supports(id),
      onPick: () => _pickImage(id),
    );
    return Form(
      child: ListView(
        padding: const EdgeInsets.all(ParfaitSpacing.lg),
        children: [
          if (!capabilities.isAvailable)
            notice(AppIcons.info, l10n.profileEditUnavailable),
          // What a save brought back comes and goes in place (MOTION-14).
          Reveal(
            key: _bannerKey,
            child: switch (state.failure) {
              final failure? => notice(
                UiIcons.errorOutline,
                _failureText(context, failure),
                PromptKind.error,
              ),
              null => null,
            },
          ),
          Reveal(
            child: state.status == ProfileEditStatus.confirmed
                ? notice(
                    UiIcons.checkCircle,
                    l10n.profileEditConfirmed,
                    PromptKind.success,
                  )
                : null,
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: ParfaitSpacing.sm,
            children: [
              field(
                ProfileField.displayName,
                'profileEditDisplayName',
                maxLength: ProfileTextLimits.maxDisplayNameLength,
              ),
              field(
                ProfileField.comment,
                'profileEditComment',
                minLines: 3,
                maxLines: 6,
                maxLength: ProfileTextLimits.maxCommentLength,
              ),
              field(
                ProfileField.webpage,
                'profileEditWebpage',
                keyboardType: TextInputType.url,
                maxLength: ProfileTextLimits.maxWebpageLength,
              ),
              imageField(
                ProfileField.avatar,
                l10n.profileEditAvatar,
                draft.values.avatarUrl,
                draft.avatar,
              ),
              imageField(
                ProfileField.background,
                l10n.profileEditBackground,
                draft.values.backgroundUrl,
                draft.background,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBody(BuildContext context, ProfileEditState state) {
    final failure = state.failure;
    if (failure != null && failure.retryable) {
      return FeedError(
        title: context.l10n.profileEditLoadFailed,
        error: failure.cause,
        retryLabel: context.l10n.retry,
        onRetry: () => unawaited(_controller.load()),
      );
    }
    final busy =
        state.status == ProfileEditStatus.loading ||
        state.status == ProfileEditStatus.submitting;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ParfaitSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: ParfaitSpacing.lg,
          children: [
            if (busy)
              const ParfaitSpinner()
            else
              const Icon(AppIcons.info, size: 52),
            Text(
              failure?.message ??
                  (busy
                      ? context.l10n.profileLoading
                      : context.l10n.profileEditLoadFailed),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ImageField extends StatelessWidget {
  const _ImageField({
    super.key,
    required this.title,
    required this.currentUrl,
    required this.selection,
    required this.avatar,
    required this.enabled,
    required this.unsupported,
    required this.onPick,
  });

  final String title;
  final String? currentUrl;
  final ProfileImageSelection? selection;
  final bool avatar;
  final bool enabled;
  final bool unsupported;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final subtitle = unsupported
        ? l10n.profileEditFieldUnsupported
        : selection == null
        ? l10n.profileEditImageChoose
        : '${selection!.width} × ${selection!.height}';
    final theme = ParfaitTheme.of(context);
    return ParfaitSurface(
      level: SurfaceLevel.group,
      borderRadius: ParfaitShape.card,
      borderSide: theme.isDark
          ? BorderSide.none
          : BorderSide(color: theme.colors.neutralHairline),
      padding: const EdgeInsets.all(ParfaitSpacing.md),
      child: avatar
          ? Row(
              spacing: ParfaitSpacing.lg,
              children: [
                _tappable(
                  context,
                  label: l10n.profileChangeAvatar,
                  borderRadius: ParfaitShape.pill,
                  badgeInset: 0,
                  child: _avatarPreview(context),
                ),
                Expanded(child: _details(context, subtitle)),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: ParfaitSpacing.md,
              children: [
                AspectRatio(
                  aspectRatio: 3.2,
                  child: _tappable(
                    context,
                    label: l10n.profileChangeBackground,
                    borderRadius: ParfaitShape.cover,
                    badgeInset: ParfaitSpacing.sm,
                    child: ClipRSuperellipse(
                      key: const ValueKey('profile-edit-background-preview'),
                      borderRadius: ParfaitShape.cover,
                      child: _backgroundPreview(context),
                    ),
                  ),
                ),
                _details(context, subtitle),
              ],
            ),
    );
  }

  /// The image itself is the control: ink over it, an edit badge in the
  /// corner, announced as a button. When the field can't be changed it is
  /// a plain image — why is said under it (unsupported) or by the page
  /// notice (editing unavailable for now).
  Widget _tappable(
    BuildContext context, {
    required String label,
    required BorderRadius borderRadius,
    required double badgeInset,
    required Widget child,
  }) {
    if (!enabled) return child;
    final colors = ParfaitTheme.colorsOf(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          // Above the image, or the image would hide the press overlay.
          Positioned.fill(
            child: ParfaitTappable(
              borderRadius: borderRadius,
              onTap: onPick,
              semanticButton: false,
              child: const SizedBox.expand(),
            ),
          ),
          PositionedDirectional(
            end: badgeInset,
            bottom: badgeInset,
            child: IgnorePointer(
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.accentSoft,
                ),
                child: Icon(AppIcons.edit, size: 14, color: colors.accentText),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _avatarPreview(BuildContext context) {
    const radius = 40.0;
    final image = selection;
    if (image == null) {
      return PersonAvatar(
        key: const ValueKey('profile-edit-avatar-preview'),
        imageUrl: currentUrl == null || currentUrl!.isEmpty ? null : currentUrl,
        radius: radius,
        ring: true,
      );
    }
    final surfaces = ParfaitTheme.of(context).colors.surfaces;
    return Container(
      key: const ValueKey('profile-edit-avatar-preview'),
      width: radius * 2,
      height: radius * 2,
      padding: const EdgeInsets.all(ParfaitSpacing.xxs),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: surfaces.pageGallery,
      ),
      child: ClipOval(
        child: Image.file(
          File(image.path),
          cacheWidth: PixivImage.feedDecodeWidthOf(context, radius * 2),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _emptyImagePreview(context),
        ),
      ),
    );
  }

  Widget _backgroundPreview(BuildContext context) {
    final image = selection;
    if (image != null) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width =
              constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : ContentWidths.form;
          return Image.file(
            File(image.path),
            cacheWidth: PixivImage.feedDecodeWidthOf(context, width),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _emptyImagePreview(context),
          );
        },
      );
    }
    final url = currentUrl;
    if (url == null || url.isEmpty) return _emptyImagePreview(context);
    return PixivImage.detail(
      url,
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
    );
  }

  Widget _emptyImagePreview(BuildContext context) => ColoredBox(
    color: ParfaitTheme.of(context).colors.surfaces.inset,
    child: const Center(child: Icon(AppIcons.illust, size: 42)),
  );

  Widget _details(BuildContext context, String subtitle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: ParfaitSpacing.xs,
    children: [
      Text(title, style: ParfaitTheme.of(context).typography.titleMedium),
      Text(subtitle, style: ParfaitTheme.of(context).typography.bodySmall),
    ],
  );
}

bool _isProfileEditable(ProfileEditState? state) =>
    state?.draft?.capabilities.isAvailable == true &&
    state!.status != ProfileEditStatus.submitting &&
    state.status != ProfileEditStatus.confirmed;
