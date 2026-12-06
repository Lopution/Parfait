import 'dart:typed_data';
import 'dart:ui';

/// A small decode of the profile cover, read to pick status bar icons that
/// contrast with the part of the cover under the status bar.
///
/// The banner paints the cover with `BoxFit.cover` anchored at the top
/// centre; [brightnessUnder] maps a band of the banner box back to the
/// sample's pixels the same way.
class BannerSample {
  BannerSample({required this.rgba, required this.width, required this.height})
    : assert(rgba.length == width * height * 4);

  /// Decode width of the sample: a status-bar band spans several of its
  /// rows on any phone, and reading it costs nothing per frame.
  static const decodeWidth = 64;

  /// Mean relative luminance at which dark and light icons have equal WCAG
  /// contrast: (L + 0.05) / 0.05 = 1.05 / (L + 0.05).
  static const contrastSplitLuminance = 0.179;

  /// `ImageByteFormat.rawRgba`: row-major RGBA, premultiplied alpha.
  final Uint8List rgba;
  final int width;
  final int height;

  int? _cachedUnderlayArgb;
  Float64List? _luminanceIntegral;

  /// The brightness of the cover inside the band [top]..[bottom] of a
  /// banner box of size [box] (logical pixels, banner coordinates).
  /// Transparent pixels show [underlay].
  Brightness brightnessUnder({
    required Size box,
    required double top,
    required double bottom,
    required Color underlay,
  }) {
    final scale = box.width / width > box.height / height
        ? box.width / width
        : box.height / height;
    // Horizontally centred: the columns the box shows.
    final cropX = (width * scale - box.width) / 2 / scale;
    final x0 = cropX.floor().clamp(0, width - 1);
    final x1 = (width - cropX).ceil().clamp(x0 + 1, width);
    final y0 = (top / scale).floor().clamp(0, height - 1);
    final y1 = (bottom / scale).ceil().clamp(y0 + 1, height);

    final integral = _integralFor(underlay);
    final stride = width + 1;
    final sum =
        integral[y1 * stride + x1] -
        integral[y0 * stride + x1] -
        integral[y1 * stride + x0] +
        integral[y0 * stride + x0];
    final mean = sum / ((x1 - x0) * (y1 - y0));
    return mean > contrastSplitLuminance ? Brightness.light : Brightness.dark;
  }

  /// Builds a 2D summed-area luminance table once per [underlay] color so
  /// per-pixel scroll updates query any banner band in O(1) without repeating
  /// `Color.computeLuminance()` (`math.pow`) loops.
  Float64List _integralFor(Color underlay) {
    final argb = underlay.toARGB32();
    final existing = _luminanceIntegral;
    if (existing != null && _cachedUnderlayArgb == argb) return existing;
    final stride = width + 1;
    final table = Float64List((height + 1) * stride);
    for (var y = 0; y < height; y++) {
      var rowSum = 0.0;
      final rowOut = (y + 1) * stride;
      final prevOut = y * stride;
      final rowIn = y * width;
      for (var x = 0; x < width; x++) {
        rowSum += _luminanceAt((rowIn + x) * 4, underlay);
        table[rowOut + x + 1] = table[prevOut + x + 1] + rowSum;
      }
    }
    _cachedUnderlayArgb = argb;
    _luminanceIntegral = table;
    return table;
  }

  double _luminanceAt(int i, Color underlay) {
    final cover = 1 - rgba[i + 3] / 255;
    double channel(int premultiplied, double under) =>
        premultiplied / 255 + cover * under;
    return Color.from(
      alpha: 1,
      red: channel(rgba[i], underlay.r),
      green: channel(rgba[i + 1], underlay.g),
      blue: channel(rgba[i + 2], underlay.b),
    ).computeLuminance();
  }
}
