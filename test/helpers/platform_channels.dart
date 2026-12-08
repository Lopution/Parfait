import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Installs a mock [MethodChannel] handler and clears it on teardown.
void mockMethodChannel(
  MethodChannel channel,
  Future<Object?>? Function(MethodCall call)? handler,
) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, handler);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

/// Installs an in-memory `SystemChannels.platform` clipboard mock and returns
/// the latest clipboard text box plus all written entries.
({
  String? Function() text,
  void Function(String?) setText,
  List<String> written,
})
mockClipboard({bool failWrite = false}) {
  String? value;
  final written = <String>[];
  mockMethodChannel(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        if (failWrite) throw PlatformException(code: 'clipboard_unavailable');
        value = (call.arguments as Map)['text'] as String?;
        if (value != null) written.add(value!);
        return null;
      case 'Clipboard.getData':
        return <String, dynamic>{'text': value};
    }
    return null;
  });
  return (text: () => value, setText: (next) => value = next, written: written);
}
