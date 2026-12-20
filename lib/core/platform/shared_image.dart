import '../reverse_image/image_input.dart';

class SharedImageRejected implements Exception {
  SharedImageRejected(this.reason);

  final String reason;

  @override
  String toString() => 'SharedImageRejected($reason)';
}

/// Validates an `ACTION_SEND image/*` payload at the Dart boundary.
///
/// The platform layer resolves the content URI into a readable file path;
/// this class enforces the accept/deny rules before anything consumes the
/// image (parent PRD R4 / android-platform-parity R4).
abstract final class SharedImageValidator {
  /// The reverse-image input ceiling; larger shares are refused here.
  static const int maxBytes = ReverseImageInputLimits.maxEncodedBytes;

  /// Validates metadata obtained from an Android content resolver before a
  /// feature opens or copies the URI. Unknown lengths are rejected by the
  /// intent boundary rather than treated as zero or unbounded.
  static void validateMetadata({
    required String mimeType,
    required int sizeBytes,
  }) {
    if (!isImageMimeType(mimeType)) {
      throw SharedImageRejected('unsupported MIME type: $mimeType');
    }
    if (sizeBytes <= 0) {
      throw SharedImageRejected('shared image is empty');
    }
    if (sizeBytes > maxBytes) {
      throw SharedImageRejected(
        'shared image too large: $sizeBytes bytes (limit $maxBytes)',
      );
    }
  }

  /// A concrete image subtype is required; a wildcard is only an intent
  /// filter and is not enough to establish the payload type.
  static bool isImageMimeType(String mimeType) {
    final normalized = mimeType.trim().toLowerCase();
    final separator = normalized.indexOf('/');
    return separator > 0 &&
        normalized.substring(0, separator) == 'image' &&
        separator + 1 < normalized.length &&
        normalized.substring(separator + 1) != '*';
  }
}
