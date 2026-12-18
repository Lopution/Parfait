import 'dart:async';

import 'package:parfait/app/icons/ui_icons.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/profile/profile_edit_controller.dart';
import 'package:parfait/core/profile/profile_edit_models.dart';
import 'package:parfait/core/profile/profile_edit_repository.dart';
import 'package:parfait/core/profile/profile_edit_store_bridge.dart';
import 'package:parfait/core/profile/profile_image.dart';
import 'package:parfait/core/reverse_image/image_input.dart';
import 'package:parfait/core/reverse_image/reverse_image_platform.dart';
import 'package:parfait/core/user/user_entity.dart';
import 'package:parfait/core/user/user_store.dart';
import 'package:parfait/features/profile/profile_edit_page.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/localized_app.dart';
import 'helpers/profile_world.dart';
import 'helpers/prompt_host.dart';
import 'helpers/image_headers.dart';
import 'helpers/reverse_image_world.dart' show FakeReverseImagePlatform;
import 'helpers/view_size.dart';
import 'helpers/waits.dart';

import 'package:parfait/app/icons/app_icons.dart';

ProfileImageSelection _imageSelection(
  String path, {
  int width = 10,
  int height = 10,
  Future<void> Function()? cleanup,
}) => ProfileImageSelection(
  path: path,
  mimeType: 'image/png',
  sizeBytes: 128,
  width: width,
  height: height,
  cleanup: cleanup,
);

ProfileEditSession _session(
  ProfileEditRepository repository, {
  ProfileEditOwner Function() readOwner = _owner,
  Future<void> Function(UserEntity user)? onConfirmed,
}) => ProfileEditSession(
  repository: repository,
  owner: _owner(),
  readOwner: readOwner,
  userId: 42,
  onConfirmed: onConfirmed ?? (_) async {},
);

/// A container whose profile editor runs the real controller.
ProviderContainer _editorContainer() => ProviderContainer.test(
  overrides: [
    profileEditControllerProvider.overrideWith2(ProfileEditController.new),
  ],
);

/// [session]'s controller after its first load, listened to as the page
/// does: unlistened, the auto-dispose controller goes mid-load.
Future<ProfileEditController> _loaded(
  ProfileEditSession session, [
  ProviderContainer? container,
]) async {
  final editor = profileEditControllerProvider(session);
  final scope = container ?? _editorContainer();
  scope.listen(editor, (_, _) {});
  final controller = scope.read(editor.notifier);
  await controller.load();
  return controller;
}

/// User 42's App API: the detail answers [users]' user (by default
/// [_user]), and a profile edit, once [editGate] opens, renames it as pixiv
/// does. [edits] logs each edit's multipart text parts.
class _ProfileApi {
  final users = UserApi(detail: _user());
  final edits = <Map<String, String>>[];
  Completer<void>? editGate;

  Map<String, ApiRoute> get routes => {
    ...users.routes,
    '/v1/user/profile/edit': (request) async {
      final parts = {
        for (final part in RegExp(
          r'name="(\w+)"\r\n\r\n([^\r]*)',
        ).allMatches(utf8.decode(request.bodyBytes)))
          part.group(1)!: part.group(2)!,
      };
      edits.add(parts);
      await editGate?.future;
      if (parts['user_name'] case final name?) {
        users.detail = users.detail.copyWith(name: name);
      }
      return jsonResponse(const <String, Object?>{});
    },
  };
}

/// Signed in as user 42 over [api]. The platform's pixiv.net session is
/// signed in as 42 too with [webSession], and absent without.
Future<ProviderContainer> _signedIn(
  _ProfileApi api, {
  bool webSession = false,
}) {
  answerWebProfileSession(webSession ? 42 : null);
  return signedInApiContainer(
    PixivApi(api.routes).client,
    account: const Account(id: '42', userId: 42, name: 'tester'),
  );
}

/// The editor's repository as the app builds it over [api]: through the
/// App API, or with [webSession] through the web, the one channel that
/// also edits the background.
Future<ProfileEditRepository> _repository(
  _ProfileApi api, {
  bool webSession = false,
}) async => (await _signedIn(
  api,
  webSession: webSession,
)).read(profileEditRepositoryProvider);

void main() {
  // Plain tests answer the web session channel too.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('builds a minimal patch from dirty supported fields only', () {
    final user = _user();
    final capabilities = ProfileCapabilities(
      editableFields: {
        ProfileField.displayName,
        ProfileField.comment,
        ProfileField.avatar,
      },
      channel: ProfileEditChannel.appApi,
    );
    final draft =
        ProfileDraft.fromUser(
          accountId: '42',
          user: user,
          capabilities: capabilities,
        ).copyWith(
          values: ProfileValues.fromUser(
            user,
          ).copyWith(displayName: 'New name', comment: 'New bio'),
          avatar: _imageSelection(
            '/private/profile-avatar.png',
            width: 320,
            height: 320,
          ),
        );

    final patch = draft.buildPatch();

    expect(patch.textFields, {
      ProfileField.displayName: 'New name',
      ProfileField.comment: 'New bio',
    });
    expect(patch.images.keys, {ProfileField.avatar});
    expect(patch.toWireFields(), {'name': 'New name', 'comment': 'New bio'});
    expect(patch.toString(), isNot(contains('/private/profile-avatar.png')));
  });

  test('validates bounded text and safe web page values', () {
    final values = ProfileValues(
      displayName: 'x' * (ProfileTextLimits.maxDisplayNameLength + 1),
      comment: 'ok',
      webpage: 'javascript:alert(1)',
    );

    final errors = ProfileTextValidator.validate(values);

    expect(errors[ProfileField.displayName], isNotNull);
    expect(errors[ProfileField.webpage], isNotNull);
  });

  test('confirmed response commits only after the ownership check', () async {
    final api = _ProfileApi();
    UserEntity? committed;
    final session = _session(
      await _repository(api),
      onConfirmed: (user) async => committed = user,
    );
    final controller = await _loaded(session);

    controller.updateText(ProfileField.displayName, 'confirmed name');
    await controller.submit();

    expect(controller.state.status, ProfileEditStatus.confirmed);
    expect(committed?.name, 'confirmed name');
    expect(api.edits, [
      {'user_name': 'confirmed name'},
    ]);
  });

  test('late confirmed response after account switch cannot commit', () async {
    final api = _ProfileApi()..editGate = Completer<void>();
    var active = _owner();
    var committed = 0;
    final session = _session(
      await _repository(api),
      readOwner: () => active,
      onConfirmed: (_) async => committed++,
    );
    final controller = await _loaded(session);

    controller.updateText(ProfileField.displayName, 'account A');
    final submit = controller.submit();
    active = const ProfileEditOwner(accountId: 'account-b');
    api.editGate!.complete();
    await submit;

    expect(controller.state.status, ProfileEditStatus.failure);
    expect(controller.state.failure?.code, ProfileEditFailureCode.staleOwner);
    expect(committed, 0);
  });

  test(
    'unsupported dirty fields stay visible and never reach the repository',
    () async {
      // The App API has no background field.
      final api = _ProfileApi();
      final controller = await _loaded(_session(await _repository(api)));

      final background = _imageSelection('/private/background.png');
      await controller.selectImage(ProfileField.background, background);
      await controller.submit();

      expect(controller.state.status, ProfileEditStatus.ready);
      expect(controller.state.fieldErrors[ProfileField.background], isNotNull);
      expect(controller.state.draft!.background, same(background));
      expect(api.edits, isEmpty);
    },
  );

  test('cancel releases selected images and leaves no stale path', () async {
    var cleanupCount = 0;
    final controller = await _loaded(
      _session(await _repository(_ProfileApi())),
    );

    await controller.selectImage(
      ProfileField.avatar,
      _imageSelection(
        '/private/avatar.png',
        cleanup: () async => cleanupCount++,
      ),
    );
    await controller.cancel();

    expect(controller.state.status, ProfileEditStatus.canceled);
    expect(controller.state.draft, isNull);
    expect(cleanupCount, 1);
  });

  test(
    'confirmed metadata updates AccountStore and canonical UserStore',
    () async {
      final credentials = FakeCredentialStore();
      final container = ProviderContainer.test(
        overrides: [credentialStoreProvider.overrideWithValue(credentials)],
      );
      await container.read(accountStoreProvider.future);
      final accountStore = container.read(accountStoreProvider.notifier);
      await accountStore.upsertAccount(
        const Account(id: 'account-a', userId: 42, name: 'old name'),
        const Credential(accessToken: 'access', refreshToken: 'refresh'),
      );
      final userStore = container.read(userStoreProvider.notifier);
      userStore.mergeAll([_user()]);

      await ProfileEditStoreCommitter(
        accountStore: accountStore,
        userStore: userStore,
      ).commit(_user().copyWith(name: 'updated name'));

      expect(
        container.read(accountStoreProvider).requireValue.current!.name,
        'updated name',
      );
      expect(userStore.get(42)!.name, 'updated name');

      // A switch landing during the save keeps A's profile out of B's
      // store; A's card still takes it.
      await accountStore.upsertAccount(
        const Account(id: 'account-b', userId: 7, name: 'b'),
        const Credential(accessToken: 'b', refreshToken: 'b'),
      );
      await accountStore.switchAccount('account-a');
      final commit = ProfileEditStoreCommitter(
        accountStore: accountStore,
        userStore: userStore,
      ).commit(_user().copyWith(name: 'late name'));
      await accountStore.switchAccount('account-b');
      container.read(userStoreProvider);
      await commit;
      expect(container.read(userStoreProvider), isEmpty);
      final cards = container.read(accountStoreProvider).requireValue.accounts;
      expect(cards.first.name, 'late name');
    },
  );

  test(
    'profile image preparation validates metadata and cleans up once',
    () async {
      final directory = testTempDir('profile-image-');
      final file = File('${directory.path}/avatar.png')
        ..writeAsBytesSync(pngHeader(320, 240));
      final platform = FakeReverseImagePlatform(file);

      final selection = await ProfileImagePreprocessor.prepare(
        platform: platform,
        reference: _pickerRef,
      );

      expect((selection.width, selection.height), (320, 240));
      await selection.dispose();
      await selection.dispose();
      expect(platform.deletedPaths, [file.path]);
    },
  );

  Future<void> pumpProfileEditor(
    WidgetTester tester, {
    bool webSession = false,
    ReverseImageInputPlatform? imagePlatform,
    Size? size,
  }) async {
    if (size != null) setViewSize(tester, size);
    final session = _session(
      await _repository(_ProfileApi(), webSession: webSession),
    );
    final container = _editorContainer();
    await _loaded(session, container);
    await tester.pumpWidget(
      localizedApp(
        container: container,
        locale: const Locale('en', 'US'),
        builder: promptHostBuilder,
        home: ProfileEditPage(
          userId: 42,
          session: session,
          imagePlatform: imagePlatform,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders beta56 field order and asks before leaving dirty form', (
    tester,
  ) async {
    await pumpProfileEditor(tester, webSession: true);

    expect(find.text('Display name'), findsOneWidget);
    expect(find.text('Bio'), findsOneWidget);
    expect(find.text('Web page'), findsOneWidget);
    expect(
      tester
          .widgetList<ParfaitTextField>(find.byType(ParfaitTextField))
          .map((field) => field.controller!.text),
      ['old name', 'old bio', 'https://example.com'],
    );
    final saveSurface = find.descendant(
      of: find.widgetWithText(ParfaitButton, 'Save profile'),
      matching: find.byType(ParfaitSurface),
    );
    expect(
      tester.getSize(saveSurface).width,
      closeTo(tester.getSize(find.byType(ParfaitTextField).first).width, 1),
    );

    // The image cards are taller than the old list tiles — the background
    // field can sit below the lazy list's viewport, so scroll it in.
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Avatar'), findsOneWidget);
    expect(find.text('Background image'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    final saveButton = find.text('Save profile');
    expect(saveButton, findsOneWidget);
    final saveButtonRect = tester.getRect(saveButton);
    final scaffoldRect = tester.getRect(find.byType(ParfaitScaffold));
    expect(saveButtonRect.top, greaterThanOrEqualTo(scaffoldRect.top));
    expect(saveButtonRect.bottom, lessThanOrEqualTo(scaffoldRect.bottom));

    // Scroll back to the top so a text field is built before dirtying it.
    await tester.drag(find.byType(ListView), const Offset(0, 900));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(ParfaitTextField).first, 'changed');
    // The leading control is a back affordance, not a "cancel" action.
    await tester.tapAndSettle(find.byIcon(UiIcons.arrowBack));
    expect(find.text('Discard unsaved changes?'), findsOneWidget);

    await tester.tapAndSettle(find.text('Cancel').last);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
  });

  group('images are tapped to change them', () {
    late _CountingImagePlatform platform;

    Future<void> pumpEditor(WidgetTester tester, {bool webSession = false}) {
      platform = _CountingImagePlatform();
      return pumpProfileEditor(
        tester,
        webSession: webSession,
        imagePlatform: platform,
        size: const Size(800, 1600),
      );
    }

    final avatar = find.byKey(const ValueKey('profile-edit-avatar-preview'));
    final background = find.byKey(
      const ValueKey('profile-edit-background-preview'),
    );

    testWidgets('tapping the avatar or the background picks an image', (
      tester,
    ) async {
      await pumpEditor(tester, webSession: true);
      // No separate button any more; each image wears an edit badge.
      expect(find.text('Choose image'), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byIcon(AppIcons.edit), findsNWidgets(2));

      await tester.tapAndSettle(avatar);
      expect(platform.picks, 1);
      await tester.tapAndSettle(background);
      expect(platform.picks, 2);

      for (final label in const ['Change avatar', 'Change background']) {
        expect(
          tester.getSemantics(find.bySemanticsLabel(label)),
          isSemantics(label: label, isButton: true, hasTapAction: true),
        );
      }
      // Both targets are well past 48dp.
      expect(tester.getSize(avatar).shortestSide, greaterThanOrEqualTo(48));
      expect(tester.getSize(background).height, greaterThanOrEqualTo(48));
    });

    testWidgets('save waits for a picked image to be read', (tester) async {
      await pumpEditor(tester);
      bool saveEnabled() =>
          tester
              .widget<ParfaitButton>(
                find.widgetWithText(ParfaitButton, 'Save profile'),
              )
              .onPressed !=
          null;
      expect(saveEnabled(), isTrue);

      platform.copy = Completer<String>();
      await tester.tap(avatar);
      await tester.pump();
      expect(saveEnabled(), isFalse);

      platform.copy!.completeError(const FileSystemException('gone'));
      await tester.pump();
      expect(saveEnabled(), isTrue);
    });

    testWidgets('image picker failure shows error prompt without throwing', (
      tester,
    ) async {
      await pumpEditor(tester);
      platform.pickError = ArgumentError('missing UTIs');
      await tester.tapAndSettle(avatar);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Choose image'), findsOneWidget);
    });

    testWidgets(
      'save bar avoids 2x keyboard inset, guards picker before await, and focuses first error',
      (tester) async {
        final platform = _CountingImagePlatform();
        final session = _session(
          await _repository(_ProfileApi(), webSession: true),
        );
        final container = _editorContainer();
        await _loaded(session, container);
        setViewSize(tester, const Size(400, 800));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(400, 800),
              viewInsets: EdgeInsets.only(bottom: 300),
            ),
            child: localizedApp(
              container: container,
              locale: const Locale('en', 'US'),
              builder: promptHostBuilder,
              home: ProfileEditPage(
                userId: 42,
                session: session,
                imagePlatform: platform,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // ParfaitScaffold already lifts bottomNavigationBar by 300px; Save
        // must sit just above y=500, never double-lifted near y=200.
        final saveRect = tester.getRect(
          find.widgetWithText(ParfaitButton, 'Save profile'),
        );
        expect(saveRect.bottom, greaterThan(450));
        expect(saveRect.bottom, lessThanOrEqualTo(500));

        // Pre-await picker lock: double tap before pickImage() settles opens
        // only one picker and disables Save until resolved.
        platform.pickGate = Completer<ReverseImageInputReference?>();
        await tester.ensureVisible(avatar);
        await tester.pumpAndSettle();
        await tester.tap(avatar);
        await tester.tap(avatar, warnIfMissed: false);
        await tester.pump();
        expect(platform.picks, 1);
        expect(
          tester
              .widget<ParfaitButton>(
                find.widgetWithText(ParfaitButton, 'Save profile'),
              )
              .onPressed,
          isNull,
        );
        platform.pickGate!.complete(null);
        await tester.pumpAndSettle();

        // Invalid webpage submit scrolls to and focuses the webpage field.
        final webpageField = find.byType(ParfaitTextField).at(2);
        await tester.ensureVisible(webpageField);
        await tester.pumpAndSettle();
        await tester.enterText(webpageField, 'javascript:alert(1)');
        await tester.pump();
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.ensureVisible(background);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ParfaitButton, 'Save profile'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<ParfaitTextField>(webpageField).focusNode!.hasFocus,
          isTrue,
        );
        final listRect = tester.getRect(find.byType(ListView));
        final webpageRect = tester.getRect(webpageField);
        expect(webpageRect.top, greaterThanOrEqualTo(listRect.top));
        expect(webpageRect.bottom, lessThanOrEqualTo(listRect.bottom));
      },
    );
  });

  test('an image picked mid-submit is released, not sent later', () async {
    final api = _ProfileApi()..editGate = Completer<void>();
    final controller = await _loaded(_session(await _repository(api)));
    controller.updateText(ProfileField.displayName, 'saved');
    final submit = controller.submit();
    var released = 0;
    await controller.selectImage(
      ProfileField.avatar,
      _imageSelection('/private/avatar.png', cleanup: () async => released++),
    );

    expect(controller.state.status, ProfileEditStatus.submitting);
    expect(released, 1);
    api.editGate!.complete();
    await submit;
  });

  testWidgets('production init keeps the auto-dispose controller alive', (
    tester,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: await _signedIn(_ProfileApi()),
        // No session: the page resolves the account asynchronously and
        // builds the editing session itself, exactly like production.
        child: localizedApp(
          locale: const Locale('en', 'US'),
          home: const ProfileEditPage(userId: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Regression for the stuck spinner: the imperative load() used to create
    // the auto-dispose notifier with zero listeners, so it was collected
    // mid-load and the rebuild's watch spawned a fresh notifier nobody
    // load()ed — the page never left the loading state.
    expect(find.text('Display name'), findsOneWidget);
    expect(find.byType(ParfaitTextField), findsWidgets);
  });

  testWidgets('a failed load offers a retry that loads the form', (
    tester,
  ) async {
    final api = _ProfileApi();
    // A dropped connection, then the detail answers.
    api.users.detailFailure = offline;
    await tester.pumpWidget(
      localizedApp(
        container: await _signedIn(api),
        locale: const Locale('en', 'US'),
        home: const ProfileEditPage(userId: 42),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Failed to load profile'), findsOneWidget);
    expect(api.users.requests, ['detail:42']);

    api.users.detailFailure = null;
    await tester.tapText('Retry');
    // Each load reads the user once: the editor's draft is the read.
    expect(api.users.requests, ['detail:42', 'detail:42']);
    expect(find.text('Display name'), findsOneWidget);
  });
}

const _pickerRef = ReverseImageInputReference(
  contentUri: 'content://picker/1',
  mimeType: 'image/png',
  sizeBytes: 128,
  hasReadUriPermission: true,
  source: ReverseImageInputSource.picker,
);

UserEntity _user() => const UserEntity(
  id: 42,
  name: 'old name',
  account: 'old-account',
  comment: 'old bio',
  webpage: 'https://example.com',
  profileImageUrl: 'https://i.pximg.net/avatar.png',
  backgroundImageUrl: 'https://i.pximg.net/background.png',
  hasDetail: true,
);

ProfileEditOwner _owner() => const ProfileEditOwner(accountId: 'account-a');

/// Picker boundary that counts requests and returns nothing, or with
/// [copy] set, a picked image whose copy waits on it.
class _CountingImagePlatform implements ReverseImageInputPlatform {
  int picks = 0;
  Completer<ReverseImageInputReference?>? pickGate;
  Completer<String>? copy;
  Object? pickError;

  @override
  Future<ReverseImageInputReference?> pickImage() async {
    picks++;
    if (pickGate case final gate?) return gate.future;
    if (pickError != null) throw pickError!;
    return copy == null ? null : _pickerRef;
  }

  @override
  Future<String> copyToOwnedFile(ReverseImageInputReference reference) =>
      copy?.future ?? (throw UnimplementedError());

  @override
  Future<void> deleteOwnedFile(String path) => throw UnimplementedError();
}
