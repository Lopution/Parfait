import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/auth/account_transfer.dart';
import 'package:parfait/core/platform/account_transfer_clipboard.dart';
import 'package:parfait/core/platform/desktop_clipboard.dart';

import 'helpers/platform_channels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(TransferClipboardMethods.channel);
  const sensitiveChannel = MethodChannel(
    DesktopSensitiveClipboardMethods.channel,
  );
  final unavailable = throwsA(
    isA<AccountTransferException>().having(
      (e) => e.code,
      'code',
      AccountTransferErrorCode.clipboardUnavailable,
    ),
  );

  test('method channel writes a fingerprint and bounded expiry', () async {
    MethodCall? received;
    mockMethodChannel(channel, (call) async {
      received = call;
      return true;
    });
    await MethodChannelTransferClipboard(
      channel,
    ).write('transfer-payload', clearAfter: const Duration(minutes: 5));

    expect(received?.method, TransferClipboardMethods.write);
    final arguments = received!.arguments as Map<Object?, Object?>;
    expect(arguments['text'], 'transfer-payload');
    expect(
      arguments['fingerprint'],
      transferClipboardFingerprint('transfer-payload'),
    );
    expect(arguments['clearAfterMs'], 300000);
  });

  test('method channel read rejects a platform fingerprint mismatch', () async {
    mockMethodChannel(
      channel,
      (_) async => {'text': 'transfer-payload', 'fingerprint': '0' * 64},
    );
    await expectLater(
      MethodChannelTransferClipboard(channel).read(),
      unavailable,
    );
  });

  test('conditional clear preserves a platform-reported replacement', () async {
    mockMethodChannel(channel, (_) async => false);
    expect(
      await MethodChannelTransferClipboard(
        channel,
      ).clearIfCurrent(transferClipboardFingerprint('transfer-payload')),
      isFalse,
    );
  });

  test(
    'desktop sensitive clipboard uses native privacy channel and falls back honestly when absent',
    () async {
      final platformCalls = <String>[];
      MethodCall? nativeWrite;
      mockMethodChannel(SystemChannels.platform, (call) async {
        platformCalls.add(call.method);
        return null;
      });
      mockMethodChannel(sensitiveChannel, (call) async {
        if (call.method == DesktopSensitiveClipboardMethods.capabilities) {
          return <String, Object?>{'sensitiveMarkSupported': true};
        }
        if (call.method == DesktopSensitiveClipboardMethods.write) {
          nativeWrite = call;
          return true;
        }
        return null;
      });

      final clipboard = FlutterTransferClipboard();
      addTearDown(clipboard.dispose);
      expect((await clipboard.capabilities()).sensitiveMarkSupported, isTrue);
      await clipboard.write(
        'transfer-payload',
        clearAfter: const Duration(minutes: 5),
      );
      expect(nativeWrite?.arguments, {'text': 'transfer-payload'});
      expect(platformCalls, isEmpty);

      mockMethodChannel(
        sensitiveChannel,
        (_) async => throw PlatformException(code: 'clipboard_unavailable'),
      );
      await expectLater(
        clipboard.write('second', clearAfter: const Duration(minutes: 5)),
        unavailable,
      );
      expect(platformCalls, isEmpty);

      mockMethodChannel(sensitiveChannel, null);
      expect((await clipboard.capabilities()).sensitiveMarkSupported, isFalse);
      await clipboard.write('fallback', clearAfter: const Duration(minutes: 5));
      expect(platformCalls, ['Clipboard.setData']);
    },
  );
}
