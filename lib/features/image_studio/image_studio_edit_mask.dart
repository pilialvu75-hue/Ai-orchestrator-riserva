import 'dart:typed_data';

/// One per-pixel coverage value, already aligned to the original photo.
abstract final class ImageStudioEditMask {
  /// Combines aligned RGBA buffers without touching unselected pixels.
  ///
  /// The mask is independent of the object or feature being edited. A value
  /// of 0 keeps the original bytes, 255 takes the edit, and intermediate
  /// values feather the boundary *only where the mask permits*. Dimensions
  /// that were not registered to the source must be rejected before this call.
  static Uint8List composite({
    required Uint8List original,
    required Uint8List edited,
    required Uint8List coverage,
    required int width,
    required int height,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        width > 4096 ||
        height > 4096 ||
        original.length != width * height * 4 ||
        edited.length != original.length ||
        coverage.length != width * height) {
      throw const FormatException('Image edit mask is not aligned to the photo.');
    }
    final result = Uint8List.fromList(original);
    for (var i = 0; i < coverage.length; i++) {
      final alpha = coverage[i];
      if (alpha == 0) continue;
      final start = i * 4;
      for (var channel = 0; channel < 4; channel++) {
        final index = start + channel;
        result[index] =
            (original[index] * (255 - alpha) + edited[index] * alpha + 127) ~/
                255;
      }
    }
    return result;
  }
}
