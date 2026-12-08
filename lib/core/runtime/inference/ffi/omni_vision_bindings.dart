import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _BuildAvailableNative = Int32 Function();
typedef _BuildAvailableDart = int Function();
typedef _ImageStartNative = Int32 Function(
  Int64,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Uint8>,
  Uint64,
  Uint32,
  Uint32,
  Int32,
  Float,
);
typedef _ImageStartDart = int Function(
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Uint8>,
  int,
  int,
  int,
  int,
  double,
);

/// Optional native image ABI. An older library can still load the existing
/// text/voice runtime: these symbols are never required by LlamaFfiLoader.
/// Successful lookup alone does not certify a model/projector pair or allow
/// auto-selection of a new backend.
final class OmniVisionBindings {
  OmniVisionBindings._(this._available, this._start);

  final _BuildAvailableDart _available;
  final _ImageStartDart _start;

  static const int maxSide = 1024;
  static const int maxPromptBytes = 256 * 1024;
  static const String mediaMarker = '<__media__>';

  static OmniVisionBindings? tryLoad(DynamicLibrary lib) {
    try {
      final result = OmniVisionBindings._(
        lib.lookupFunction<_BuildAvailableNative, _BuildAvailableDart>(
          'llb_omni_vision_build_available',
        ),
        lib.lookupFunction<_ImageStartNative, _ImageStartDart>(
          'llb_session_start_gen_image_rgb',
        ),
      );
      return result._available() == 1 ? result : null;
    } on ArgumentError {
      return null;
    }
  }

  /// Validate before allocating or crossing the native boundary.
  static void validate({
    required int sessionId,
    required String formattedPrompt,
    required String projectorPath,
    required Uint8List rgb,
    required int width,
    required int height,
    required int maxTokens,
    required double temperature,
  }) {
    if (sessionId <= 0 ||
        width <= 0 ||
        height <= 0 ||
        width > maxSide ||
        height > maxSide ||
        rgb.length != width * height * 3 ||
        maxTokens <= 0 ||
        maxTokens > 2048 ||
        !temperature.isFinite ||
        temperature < 0 ||
        temperature > 2) {
      throw ArgumentError('Invalid bounded resident vision request');
    }
    final first = formattedPrompt.indexOf(mediaMarker);
    if (first < 0 ||
        formattedPrompt.indexOf(mediaMarker, first + mediaMarker.length) >= 0 ||
        formattedPrompt.contains('\u0000') ||
        utf8.encode(formattedPrompt).length > maxPromptBytes ||
        projectorPath.trim().isEmpty ||
        projectorPath.contains('\u0000') ||
        utf8.encode(projectorPath).length > 4096) {
      throw ArgumentError('Invalid Omni prompt or projector path');
    }
  }

  /// Called only by the owner of the existing resident session, from its
  /// existing serialized inference path. No new session is created here.
  /// Native copies the prompt, projector path and bounded RGB before return;
  /// the ordinary poll/cancel/release ABI remains responsible for streaming.
  int startImage({
    required int sessionId,
    required String formattedPrompt,
    required String projectorPath,
    required Uint8List rgb,
    required int width,
    required int height,
    required int maxTokens,
    required double temperature,
  }) {
    validate(
      sessionId: sessionId,
      formattedPrompt: formattedPrompt,
      projectorPath: projectorPath,
      rgb: rgb,
      width: width,
      height: height,
      maxTokens: maxTokens,
      temperature: temperature,
    );
    final prompt = formattedPrompt.toNativeUtf8(allocator: calloc);
    Pointer<Utf8> projector = nullptr;
    Pointer<Uint8> pixels = nullptr;
    try {
      projector = projectorPath.toNativeUtf8(allocator: calloc);
      pixels = calloc<Uint8>(rgb.length);
      pixels.asTypedList(rgb.length).setAll(0, rgb);
      return _start(sessionId, prompt, projector, pixels, rgb.length, width,
          height, maxTokens, temperature);
    } finally {
      if (pixels != nullptr) calloc.free(pixels);
      if (projector != nullptr) calloc.free(projector);
      calloc.free(prompt);
    }
  }
}
