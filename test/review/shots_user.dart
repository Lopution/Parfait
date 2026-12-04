import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/ui/ui.dart' show ParfaitMenuRow;
import 'review_support.dart';
import 'package:parfait/app/icons/app_icons.dart';

/// Artist profile, profile edit and the /me page.
void main() {
  const user = '/recommended/user/99';

  testShot('user/profile', location: user, variants: {...ShotVariant.values});
  testShot('user/profile-edit', location: '/recommended/profile/99/edit');
  // No cover: the header takes the avatar's ambient light (THEME-19),
  // colourful and neutral, expanded and collapsed.
  for (final id in reviewCoverlessUsers) {
    testShot('user/profile-no-cover-$id', location: '/recommended/user/$id');
    testShot(
      'user/profile-no-cover-$id-collapsed',
      location: '/recommended/user/$id',
      before: (tester, router) async {
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(400);
      },
    );
  }
  // The about tab: the introduction carries the translate button.
  testShot(
    'user/profile-about',
    location: user,
    before: (tester, router) async {
      await tester.tap(find.text('关于'));
    },
  );
  testShot(
    'user/me',
    location: '/me',
    variants: {ShotVariant.dark, ...overflowVariants, ShotVariant.largeText},
  );

  // Bookmarks by kind: your novel bookmarks under the kind, visibility and
  // tag menus; someone else's bookmarks with the kind menu alone.
  Future<void> pickNovels(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('profile-filter-kind')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(
      find.descendant(
        of: find.byType(ParfaitMenuRow),
        matching: find.byIcon(AppIcons.novel),
      ),
    );
  }

  testShot(
    'user/me-novel-bookmarks',
    location: '/me',
    variants: {ShotVariant.dark, ...overflowVariants},
    before: (tester, router) => pickNovels(tester),
  );
  testShot(
    'user/profile-bookmarks',
    location: user,
    before: (tester, router) async {
      await tester.tap(find.text('收藏'));
      // The illust grid's placeholders keep animating: frames until the tab
      // has slid in.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await pickNovels(tester);
    },
  );
  testShot(
    'user/profile-loading',
    location: user,
    state: 'loading',
    setup: ReviewSetup(api: {'/v1/user/detail': reviewLoading()}),
  );
  testShot(
    'user/profile-error',
    location: user,
    state: 'error',
    setup: ReviewSetup(api: {'/v1/user/detail': reviewError()}),
  );
  testShot(
    'user/profile-no-works',
    location: user,
    state: 'empty',
    setup: ReviewSetup(
      api: {
        '/v1/user/illusts': reviewEmpty('illusts'),
        '/v1/user/novels': reviewEmpty('novels'),
      },
    ),
  );
}
