import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/core/image/jpeg_edge_safe_resize_image.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'helpers/image_network.dart';

/// A white JPEG 62 pixels wide whose last block pads its right edge with
/// black, the way pixiv pads with zeros: encoded 64 wide, then declared 62.
Future<Uint8List> _paddedJpeg() async {
  final pixels = Uint8List(64 * 8 * 4)..fillRange(0, 64 * 8 * 4, 255);
  for (final x in [62, 63]) {
    for (var y = 0; y < 8; y++) {
      final offset = (y * 64 + x) * 4;
      pixels[offset] = 0;
      pixels[offset + 1] = 0;
      pixels[offset + 2] = 0;
    }
  }
  final bytes = Uint8List.fromList(
    await native.mediaEncodeJpegRgba(
      width: 64,
      height: 8,
      rgba: pixels,
      quality: 100,
    ),
  );
  for (var i = 0; i + 8 < bytes.length; i++) {
    if (bytes[i] == 0xFF && bytes[i + 1] == 0xC0) {
      bytes[i + 8] = 62; // The frame width's low byte.
      return bytes;
    }
  }
  throw StateError('no baseline frame header');
}

/// The darkest channel of the image's right-hand column.
Future<int> _rightEdgeMin(ui.Image image) async {
  final data = (await image.toByteData())!;
  return [
    for (var y = 0; y < image.height; y++)
      for (var c = 0; c < 3; c++)
        data.getUint8((y * image.width + image.width - 1) * 4 + c),
  ].reduce(math.min);
}

void main() {
  testWidgets('a shrunk JPEG keeps the padding past its edge out', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final bytes = await _paddedJpeg();
      // 54 of 62 shrinks by 7/8, 23 by 3/8: the last pixel of either
      // spans the padding.
      for (final width in [54, 23]) {
        final plain = await firstFrame(
          ResizeImage(MemoryImage(Uint8List.fromList(bytes)), width: width),
        );
        expect(await _rightEdgeMin(plain), lessThan(200), reason: 'fixture');
        final safe = await firstFrame(
          JpegEdgeSafeResizeImage(
            MemoryImage(Uint8List.fromList(bytes)),
            width: width,
          ),
        );
        expect(safe.width, greaterThanOrEqualTo(width));
        expect(await _rightEdgeMin(safe), greaterThan(240), reason: '$width');
      }
      // The history cover of a 382-wide file: no clean width below it.
      expect(jpegEdgeSafeDecodeWidth(352, 382), 382);
      expect(jpegEdgeSafeDecodeWidth(180, 382), 191);
      // High-resolution odd-width originals downsample instead of falling back
      // to full-resolution decode, while still picking a nearby clean n/8 step
      // when one sits within 1.25x of target.
      expect(jpegEdgeSafeDecodeWidth(400, 3001), 400);
      expect(jpegEdgeSafeDecodeWidth(1200, 3002), 1200);
      expect(jpegEdgeSafeDecodeWidth(1080, 2400), 1200);
      // Capped tall strips never exceed maxWidth even when rounding for DCT.
      final tallCap = cappedDecodeWidth(1000, 20000, 8000000)!;
      expect(
        jpegEdgeSafeDecodeWidth(1000, 1000, maxWidth: tallCap),
        lessThanOrEqualTo(tallCap),
      );
      expect(jpegEdgeSafeDecodeWidth(tallCap, 1000, maxWidth: tallCap), 625);
      expect(jpegEdgeSafeDecodeWidth(tallCap, 999, maxWidth: tallCap), tallCap);
    });
  });

  test('appliesTo matches JPEG suffixes case-insensitively before ?/#', () {
    expect(
      JpegEdgeSafeResizeImage.appliesTo('https://i.pximg.net/a.jpg'),
      isTrue,
    );
    expect(
      JpegEdgeSafeResizeImage.appliesTo('https://i.pximg.net/a.JPG?x=1'),
      isTrue,
    );
    expect(
      JpegEdgeSafeResizeImage.appliesTo('https://i.pximg.net/a.Jpeg#frag'),
      isTrue,
    );
    expect(
      JpegEdgeSafeResizeImage.appliesTo('https://i.pximg.net/a.png?f=a.jpg'),
      isFalse,
    );
    expect(
      JpegEdgeSafeResizeImage.appliesTo('https://i.pximg.net/a.jpg.png'),
      isFalse,
    );
    expect(JpegEdgeSafeResizeImage.appliesTo(''), isFalse);
    expect(JpegEdgeSafeResizeImage.appliesTo('.jp'), isFalse);
  });
}
