import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/platform/intent_router.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/reverse_image/image_input.dart';

import 'helpers/platform_channels.dart';
import 'helpers/waits.dart';

AndroidIntentInput _send({
  String uri = 'content://share/1',
  String mimeType = 'image/png',
  int sizeBytes = 1,
  bool hasReadUriPermission = true,
  Set<String> extraKeys = const {AndroidIntentInput.streamExtra},
}) => AndroidIntentInput(
  action: AndroidIntentInput.sendAction,
  uri: Uri.parse(uri),
  mimeType: mimeType,
  sizeBytes: sizeBytes,
  hasReadUriPermission: hasReadUriPermission,
  extraKeys: extraKeys,
);

void main() {
  group('Android intent boundary', () {
    test('routes only an explicit VIEW deep link', () {
      final result = IntentRouter.routeIntent(
        AndroidIntentInput(
          action: AndroidIntentInput.viewAction,
          uri: Uri.parse('https://www.pixiv.net/artworks/123'),
        ),
      );
      expect(result, isA<RoutedAndroidIntent>());
      expect((result as RoutedAndroidIntent).route, isA<IllustRoute>());
    });

    test('rejects SEND without the exact stream extra and read grant', () {
      final result = IntentRouter.routeIntent(
        _send(sizeBytes: 128, hasReadUriPermission: false, extraKeys: const {}),
      );
      expect(result, isA<RejectedAndroidIntent>());
      expect(
        (result as RejectedAndroidIntent).code,
        AndroidIntentRejectionCode.missingStreamExtra,
      );
    });

    test(
      'accepts a bounded content URI only with the stream extra and grant',
      () {
        final result = IntentRouter.routeIntent(
          _send(mimeType: 'IMAGE/PNG', sizeBytes: 128),
        );
        expect(result, isA<SharedImageAndroidIntent>());
        final image = result as SharedImageAndroidIntent;
        expect(image.contentUri.toString(), 'content://share/1');
        expect(image.sizeBytes, 128);
      },
    );

    test('rejects foreign, file and oversized shared payloads', () {
      for (final input in [
        _send(uri: 'file:///sdcard/a.png'),
        _send(mimeType: 'text/plain'),
        _send(sizeBytes: ReverseImageInputLimits.maxEncodedBytes + 1),
      ]) {
        expect(IntentRouter.routeIntent(input), isA<RejectedAndroidIntent>());
      }
    });
  });

  group('MethodChannelSafTree', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('parfait/saf_tree');

    Future<PickedDocument?> pick() => const MethodChannelSafTree().pickDocument(
      label: 'TXT',
      extensions: const ['txt'],
      mimeTypes: const ['text/plain'],
      maxBytes: 4,
    );

    test('pickDocument reads the host copy and deletes it', () async {
      final dir = testTempDir('saf-pick');
      final copy = File('${dir.path}/input')..writeAsBytesSync([1, 2, 3]);
      final calls = <MethodCall>[];
      mockMethodChannel(channel, (call) async {
        calls.add(call);
        return call.method == 'pickDocument'
            ? 'content://d/1'
            : {'path': copy.path, 'name': 'a.txt', 'sizeBytes': 3};
      });

      final picked = await pick();

      expect(picked!.name, 'a.txt');
      expect(picked.bytes, [1, 2, 3]);
      expect(copy.existsSync(), isFalse);
      expect(calls.last.arguments, {'uri': 'content://d/1', 'maxBytes': 4});
    });

    test('pickDocument maps the host limit to DocumentTooLargeException', () {
      mockMethodChannel(channel, (call) async {
        if (call.method == 'pickDocument') return 'content://d/1';
        throw PlatformException(code: 'saf_too_large');
      });

      expect(pick(), throwsA(isA<DocumentTooLargeException>()));
    });
  });
}
