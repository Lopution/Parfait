import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/download/download_providers.dart';
import '../format/app_format.dart';
import '../ui/controls/parfait_badge.dart';

/// Restrained live active + failed download count indicator for [ShellRail]
/// (`0` `material_ui`).
class DownloadCountPill extends StatelessWidget {
  const DownloadCountPill({super.key});

  @override
  Widget build(BuildContext context) {
    if (context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
        null) {
      return const SizedBox.shrink();
    }
    return const _LiveDownloadCountPill();
  }
}

class _LiveDownloadCountPill extends ConsumerWidget {
  const _LiveDownloadCountPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats =
        ref.watch(downloadStatsProvider).value ??
        (active: 0, failed: 0, total: 0);
    final attention = stats.active + stats.failed;
    if (attention <= 0) return const SizedBox.shrink();
    return ParfaitBadge(
      key: const Key('rail-downloads-count'),
      label: AppFormat.count(context, attention),
      tone: stats.active > 0
          ? ParfaitBadgeTone.accent
          : ParfaitBadgeTone.neutral,
    );
  }
}

/// Compact rail icon wrapper attaching a restrained download count badge when
/// active or failed downloads exist (`0` `material_ui`).
class DownloadCountBadgeIcon extends StatelessWidget {
  const DownloadCountBadgeIcon({
    super.key,
    required this.child,
    this.enabled = true,
  });

  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled ||
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
            null) {
      return child;
    }
    return _LiveDownloadCountBadgeIcon(child: child);
  }
}

class _LiveDownloadCountBadgeIcon extends ConsumerWidget {
  const _LiveDownloadCountBadgeIcon({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats =
        ref.watch(downloadStatsProvider).value ??
        (active: 0, failed: 0, total: 0);
    final attention = stats.active + stats.failed;
    if (attention <= 0) return child;
    return ParfaitBadgeOverlay(
      key: const Key('rail-downloads-count'),
      label: AppFormat.count(context, attention),
      tone: stats.active > 0
          ? ParfaitBadgeTone.accent
          : ParfaitBadgeTone.neutral,
      child: child,
    );
  }
}
