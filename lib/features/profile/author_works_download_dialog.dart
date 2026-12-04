import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_dialog.dart';
import '../../app/widgets/app_spinner.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/settings/settings_control.dart';
import '../../core/download/author_works_enumerator.dart';
import '../../core/errors/error_category.dart';
import '../../core/download/illust_download_coordinator.dart';
import '../../core/network/pixiv_http_client.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/settings/settings_enums.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';

/// Enumerating → confirming flow behind the author page's "download all"
/// action. Pops with the submitted group size on
/// confirm, null on cancel/failure.
class AuthorWorksDownloadDialog extends ConsumerStatefulWidget {
  const AuthorWorksDownloadDialog({
    super.key,
    required this.userId,
    required this.enumerator,
  });

  final int userId;
  final AuthorWorksEnumerator enumerator;

  @override
  ConsumerState<AuthorWorksDownloadDialog> createState() =>
      _AuthorWorksDownloadDialogState();
}

enum _Phase { enumerating, confirming, failed }

class _AuthorWorksDownloadDialogState
    extends ConsumerState<AuthorWorksDownloadDialog> {
  CancelToken _cancelToken = CancelToken();
  _Phase _phase = _Phase.enumerating;
  int _scanned = 0;
  AuthorWorksResult? _result;
  Object? _error;
  bool _submitting = false;
  bool _artistSubfolder = false;
  bool _includeUgoira = false;

  @override
  void initState() {
    super.initState();
    unawaited(_enumerate());
  }

  @override
  void dispose() {
    _cancelToken.cancel();
    super.dispose();
  }

  Future<void> _enumerate() async {
    try {
      final result = await widget.enumerator.enumerate(
        widget.userId,
        cancelToken: _cancelToken,
        onProgress: (works) {
          if (mounted) setState(() => _scanned = works);
        },
      );
      if (!mounted) return;
      if (result.isEmpty) {
        setState(() => _phase = _Phase.failed);
      } else {
        setState(() {
          _result = result;
          _phase = _Phase.confirming;
        });
      }
    } catch (error) {
      if (!mounted || _phase != _Phase.enumerating) return;
      setState(() {
        _error = error;
        _phase = _Phase.failed;
      });
    }
  }

  void _cancel() {
    _cancelToken.cancel();
    Navigator.of(context).pop();
  }

  void _retry() {
    if (_result != null) {
      setState(() {
        _error = null;
        _phase = _Phase.confirming;
      });
      unawaited(_confirm());
      return;
    }
    _cancelToken = CancelToken();
    setState(() {
      _error = null;
      _scanned = 0;
      _phase = _Phase.enumerating;
    });
    unawaited(_enumerate());
  }

  Future<void> _confirm() async {
    // A second tap can land before the rebuild that disables the button.
    if (_submitting) return;
    final result = _result!;
    final works = result.works;
    final ugoiraWorks = _includeUgoira ? result.ugoiraWorks : const <Never>[];
    if (works.isEmpty && ugoiraWorks.isEmpty) return;
    setState(() => _submitting = true);
    // Submission failure (ownership, validation, channel) must stay visible —
    // it surfaces as the dialog's failure state instead of a silent pop.
    try {
      final submission = await ref
          .read(illustDownloadCoordinatorProvider)
          .downloadAuthorWorks(
            works: works,
            ugoiraWorks: ugoiraWorks,
            namingRule: ref.read(namingRuleProvider),
            subfolderMode: _artistSubfolder
                ? DownloadSubfolderMode.byArtist
                : null,
          );
      if (!mounted) return;
      // A dialog already on its way out stays mounted through its exit
      // animation; popping then would close the page under it. One covered
      // by a page opened meanwhile (a share) is removed from under it.
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final count = submission.group?.childCount ?? 0;
      if (route.isCurrent) {
        Navigator.of(context).pop(count);
      } else {
        Navigator.of(context).removeRoute(route, count);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _phase = _Phase.failed;
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return switch (_phase) {
      _Phase.enumerating => AppAlertDialog(
        title: Text(l10n.downloadAuthorWorksTitle),
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppSpinner(size: 20, strokeWidth: 2),
            const SizedBox(width: FuncSpacing.lg),
            Flexible(child: Text(l10n.downloadAuthorEnumerating(_scanned))),
          ],
        ),
        actions: [
          ParfaitButton.quiet(onPressed: _cancel, child: Text(l10n.cancel)),
        ],
      ),
      _Phase.confirming => AppAlertDialog(
        title: Text(l10n.downloadAuthorWorksTitle),
        content: Builder(
          builder: (context) {
            final result = _result!;
            final pages = ref
                .read(illustDownloadCoordinatorProvider)
                .authorWorksRequests(result.works)
                .length;
            final ugoiraCount = result.ugoiraWorks.length;
            final showArtistSubfolder =
                ref.watch(downloadSubfolderModeProvider) ==
                    DownloadSubfolderMode.none &&
                ParfaitTheme.of(context).platform != TargetPlatform.iOS;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (result.works.isEmpty && ugoiraCount > 0)
                  Text(l10n.downloadAuthorUgoiraOnlyHint(ugoiraCount))
                else if (ugoiraCount > 0 && _includeUgoira)
                  Text(
                    l10n.downloadAuthorConfirmBodyWithUgoira(
                      result.works.length,
                      pages,
                      ugoiraCount,
                    ),
                  )
                else
                  Text(
                    l10n.downloadAuthorConfirmBody(result.works.length, pages),
                  ),
                if (result.truncated) ...[
                  const SizedBox(height: FuncSpacing.sm),
                  Text(
                    l10n.downloadAuthorTruncated(
                      AuthorWorksEnumerator.maxWorks,
                    ),
                  ),
                ],
                if (ugoiraCount > 0) ...[
                  const SizedBox(height: FuncSpacing.sm),
                  SettingsControl(
                    title: Text(l10n.downloadAuthorIncludeUgoira(ugoiraCount)),
                    value: _includeUgoira,
                    onChanged: _submitting
                        ? null
                        : (value) => setState(() => _includeUgoira = value),
                  ),
                ],
                if (showArtistSubfolder) ...[
                  const SizedBox(height: FuncSpacing.sm),
                  SettingsControl(
                    title: Text(l10n.downloadAuthorSubfolderToggle),
                    value: _artistSubfolder,
                    onChanged: _submitting
                        ? null
                        : (value) => setState(() => _artistSubfolder = value),
                  ),
                ],
              ],
            );
          },
        ),
        // The submission cannot be taken back once sent: both actions
        // wait for it.
        actions: [
          ParfaitButton.quiet(
            onPressed: _submitting ? null : _cancel,
            child: Text(l10n.cancel),
          ),
          ParfaitButton.primary(
            onPressed:
                _submitting || (_result!.works.isEmpty && !_includeUgoira)
                ? null
                : _confirm,
            child: Text(l10n.confirm),
          ),
        ],
      ),
      _Phase.failed => AppAlertDialog(
        title: Text(l10n.downloadAuthorWorksTitle),
        content: _error == null
            ? Text(l10n.downloadAuthorEmpty)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.errorWithReason(
                      l10n.downloadAuthorFailed,
                      errorCategoryText(context, categorizeError(_error!)),
                    ),
                  ),
                  FailureReport(
                    action: l10n.downloadAuthorFailed,
                    error: _error!,
                  ),
                ],
              ),
        actions: [
          ParfaitButton.quiet(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.dismiss),
          ),
          if (_error != null)
            ParfaitButton.primary(onPressed: _retry, child: Text(l10n.retry)),
        ],
      ),
    };
  }
}
