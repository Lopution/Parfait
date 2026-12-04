import 'dart:async';
import 'package:parfait/app/ui/ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/theme/system_colors.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/navigation/home_destination.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_providers.dart';
import 'package:parfait/core/settings/arrangement.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'review_support.dart';

/// Every settings subpage. Settings are the densest text in the app, so
/// each page runs in the overflow languages and at 1.3x text too.
void main() {
  const pages = {
    'index': '/settings/all',
    'account': '/settings/account',
    'theme': '/settings/theme',
    'language': '/settings/language',
    'translate': '/settings/translate',
    'translate-credentials': '/settings/translate/credentials/google',
    'network': '/settings/network',
    'network-probe': '/settings/network/probe',
    'network-advanced': '/settings/network/advanced',
    'frame-probe': '/settings/frame-probe',
    'browse': '/settings/browse',
    'browse-recommendation': '/settings/browse/recommendation',
    'navigation': '/settings/navigation',
    'bottom-bar': '/settings/navigation/bottom-bar',
    'motion': '/settings/motion',
    'download': '/settings/download',
    'download-destination': '/settings/download/destination',
    'muted': '/settings/muted',
    'backup': '/settings/backup',
    'tasks': '/settings/tasks',
    'about': '/settings/about',
    'about-licenses': '/settings/about/licenses',
  };
  for (final MapEntry(key: name, value: location) in pages.entries) {
    testShot(
      'settings/$name',
      location: location,
      variants: {ShotVariant.dark, ...overflowVariants, ShotVariant.largeText},
    );
  }
  // A query that matches a page, settings by title and one by an option.
  testShot(
    'settings/index-search',
    location: '/settings/all',
    variants: {ShotVariant.dark, ShotVariant.largeText},
    before: (tester, router) async {
      await tester.enterText(find.byType(ParfaitPageSearchBar), '图');
    },
  );
  // Recommended and search off the bar: the bar, the editor and the way
  // back to them from Me.
  Future<void> rearrange(WidgetTester tester, GoRouter router) async {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ParfaitScaffold).first),
    );
    await tester.runAsync(
      () => saveHomeArrangement(
        container.read(settingsProvider.notifier),
        const Arrangement(
          shown: [
            HomeDestination.ranking,
            HomeDestination.newWorks,
            HomeDestination.me,
          ],
          hidden: [HomeDestination.recommended, HomeDestination.search],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testShot(
    'settings/me-rearranged',
    location: '/settings',
    variants: {ShotVariant.dark, ShotVariant.ru},
    before: rearrange,
  );
  // A blue system accent: actions, selection pills, and active controls turn blue
  // while monochrome Me/Settings icons follow surface/selection tokens cleanly.
  testShot(
    'settings/me-system-colors',
    location: '/settings',
    setup: ReviewSetup(
      history: reviewHistory(),
      overrides: [
        systemColorSchemesProvider.overrideWith(
          (ref) async => SystemColorSchemes.fromSeed(const Color(0xFF4A6FD0)),
        ),
      ],
    ),
    before: (tester, router) async {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ParfaitScaffold).first),
      );
      // The container lives in the real zone: its futures resolve there.
      await tester.runAsync(() async {
        await container
            .read(settingsProvider.notifier)
            .setFollowSystemColors(true);
        await container.read(systemColorSchemesProvider.future);
      });
      await tester.pumpAndSettle();
    },
  );
  testShot(
    'settings/browse-recommendation-populated',
    location: '/settings/browse/recommendation',
    variants: {ShotVariant.dark, ShotVariant.largeText},
    before: (tester, router) async {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ParfaitScaffold).first),
      );
      final accountId =
          container.read(accountStoreProvider).value?.usableCurrent?.id ??
          '100';
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      await tester.runAsync(
        () => container
            .read(settingsProvider.notifier)
            .setRecommendationMode(RecommendationMode.personalized),
      );
      await repo.recordSignal(
        RecommendationSignal(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.illust,
          workId: 1001,
          authorId: 44,
          authorName: 'Mika Pikazo',
          signalKind: RecommendationSignalKind.bookmark,
          weight: 6.0,
          tags: const ['赛博朋克', '夜景', '星海', '少女', '厚涂', '水彩'],
          occurredAt: now,
        ),
      );
      await repo.recordSignal(
        RecommendationSignal(
          accountId: accountId,
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.illust,
          workId: 1002,
          authorId: 55,
          authorName: 'ASK',
          signalKind: RecommendationSignalKind.download,
          weight: 5.0,
          tags: const ['幻想', '光影'],
          occurredAt: now.subtract(const Duration(hours: 2)),
        ),
      );
      await repo.addSoftDislikeForWork(
        accountId: accountId,
        entity: IllustEntity.fromJson({
          'id': 9001,
          'title': '不感兴趣的示例作品',
          'type': 'illust',
          'image_urls': {
            'square_medium': 'https://i.pximg.net/c/360x360_70/a.jpg',
            'medium': 'https://i.pximg.net/c/540x540_70/a.jpg',
            'large': 'https://i.pximg.net/c/600x1200_90/a.jpg',
          },
          'caption': '',
          'restrict': 0,
          'user': {
            'id': 88,
            'name': 'Author88',
            'account': 'a88',
            'profile_image_urls': {'medium': 'https://i.pximg.net/u88.jpg'},
          },
          'tags': [
            {'name': 'mecha'},
          ],
          'tools': const <String>[],
          'create_date': '2026-12-01T00:00:00+09:00',
          'page_count': 1,
          'width': 800,
          'height': 600,
          'sanity_level': 2,
          'x_restrict': 0,
          'total_view': 100,
          'total_bookmarks': 10,
          'is_bookmarked': false,
          'visible': true,
          'is_muted': false,
        }),
      );
    },
  );
  testShot(
    'settings/bottom-bar-rearranged',
    location: '/settings/navigation',
    variants: {ShotVariant.dark, ...overflowVariants, ShotVariant.largeText},
    before: (tester, router) async {
      await rearrange(tester, router);
      unawaited(router.push('/settings/navigation/bottom-bar'));
      await tester.pumpAndSettle();
    },
  );
}
