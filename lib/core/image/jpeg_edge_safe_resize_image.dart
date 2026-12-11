import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// A [ResizeImage] that caps total decoded pixels to [_maxDecodePixels] so
/// extreme tall strips never allocate 40–80 MB GPU textures.
class BoundedResizeImage extends ResizeImage {
  const BoundedResizeImage(super.imageProvider, {required int width})
    : super(width: width);

  int adjustWidth(int width, int intrinsicWidth) => width;

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(
    key,
    (buffer, {getTargetSize}) => decode(
      buffer,
      getTargetSize: getTargetSize == null
          ? null
          : (w, h) {
              final size = getTargetSize(w, h);
              final width = size.width;
              if (width == null) return size;
              final cap = cappedDecodeWidth(w, h, _maxDecodePixels);
              final bounded = cap != null && width > cap ? cap : width;
              return ui.TargetImageSize(width: adjustWidth(bounded, w));
            },
    ),
  );
}

/// A [BoundedResizeImage] for JPEG files that never leaves a stray column on
/// the right edge.
class JpegEdgeSafeResizeImage extends BoundedResizeImage {
  const JpegEdgeSafeResizeImage(super.imageProvider, {required super.width});

  @override
  int adjustWidth(int width, int intrinsicWidth) =>
      jpegEdgeSafeDecodeWidth(width, intrinsicWidth);

  /// Whether [url] names a JPEG file, the only kind decoded by DCT blocks.
  static bool appliesTo(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.endsWith('.jpg') || path.endsWith('.jpeg');
  }
}

/// Intrinsic width threshold up to which a JPEG always rounds up to a whole
/// `n/8` DCT block multiple (preventing green zero-padded right edges on small
/// thumbnails such as Pixiv's 382px covers). Above this width, odd-width
/// high-resolution originals downsample to [target] unless a clean `n/8`
/// multiple lies within 1.25x of [target], avoiding 40-100+ MB full-res
/// decodes (`IMG-13`).
const int kJpegEdgeSafeMaxIntrinsicWidth = 1024;

/// The smallest width of at least [target] that a JPEG [intrinsic] pixels
/// wide shrinks to in whole pixels: `intrinsic * n / 8` for some `n` in `1..8`,
/// bounded for high-resolution sources above [kJpegEdgeSafeMaxIntrinsicWidth].
int jpegEdgeSafeDecodeWidth(int target, int intrinsic) {
  if (target >= intrinsic) return target;
  final highResCap = intrinsic > kJpegEdgeSafeMaxIntrinsicWidth
      ? (target * 5) ~/ 4
      : intrinsic;
  for (var n = 1; n < _dctBlock; n++) {
    if (intrinsic * n % _dctBlock != 0) continue;
    final width = intrinsic * n ~/ _dctBlock;
    if (width >= target && width <= highResCap) return width;
  }
  return intrinsic > kJpegEdgeSafeMaxIntrinsicWidth ? target : intrinsic;
}

/// The JPEG block size, the denominator of every scale a decoder applies.
const _dctBlock = 8;

/// Returns a capped decode width keeping `w * h <= maxPixels`, or `null` when
/// the intrinsic dimensions already fit.
int? cappedDecodeWidth(int w, int h, int maxPixels) {
  if (w <= 0 || h <= 0 || w * h <= maxPixels) return null;
  final target = math.sqrt(maxPixels * w / h).floor();
  return target > 0 ? target : null;
}

/// Soft decoded pixel ceiling (~32 MB RGBA) so extreme vertical comics stay
/// sharp on 4x screens while never decoding into 80+ MB GPU textures.
const _maxDecodePixels = 8000000;
