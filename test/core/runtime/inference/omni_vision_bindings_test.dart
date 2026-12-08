import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/core/runtime/inference/ffi/omni_vision_bindings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  void validate({
    int session = 19,
    String prompt = '<__media__> color?',
    String path = '/tmp/test-projector.gguf',
    int width = 1,
    int height = 1,
    int length = 3,
    int tokens = 32,
    double temperature = 0.5,
  }) {
    OmniVisionBindings.validate(
      sessionId: session,
      formattedPrompt: prompt,
      projectorPath: path,
      rgb: Uint8List(length),
      width: width,
      height: height,
      maxTokens: tokens,
      temperature: temperature,
    );
  }

  test('bounded resident image accepts a complete single RGB frame', () {
    expect(validate, returnsNormally);
  });
  test('invalid images and context arguments fail before allocation', () {
    for (final attempt in <void Function()>[
      () => validate(session: 0),
      () => validate(width: 0),
      () => validate(width: 1025),
      () => validate(length: 2),
      () => validate(tokens: 0),
      () => validate(tokens: 2049),
      () => validate(temperature: double.nan),
      () => validate(temperature: -0.1),
      () => validate(prompt: 'no image'),
      () => validate(prompt: '<__media__><__media__>'),
      () => validate(prompt: '<__media__>\u0000'),
      () => validate(path: ' '),
      () => validate(path: '/tmp/\u0000bad'),
    ]) {
      expect(attempt, throwsArgumentError);
    }
  });
  test('missing optional native symbols do not break legacy loading', () {
    expect(OmniVisionBindings.tryLoad(DynamicLibrary.process()), isNull);
  });
  final fixture = Platform.environment['AIVEXUS_OMNI_FFI_TEST_LIBRARY'];
  final disabled = Platform.environment['AIVEXUS_OMNI_FFI_DISABLED_LIBRARY'];
  test('enabled ABI passes session, prompt, path and exact RGB bytes', () {
    final binding = OmniVisionBindings.tryLoad(DynamicLibrary.open(fixture!));
    expect(binding, isNotNull);
    expect(binding!.startImage(
      sessionId: 19,
      formattedPrompt: '<__media__> color?',
      projectorPath: '/tmp/test-projector.gguf',
      rgb: Uint8List.fromList([1, 2, 3]),
      width: 1,
      height: 1,
      maxTokens: 32,
      temperature: 0.5,
    ), 123);
  }, skip: fixture == null ? 'Native fixture not supplied' : false);
  test('present but disabled native ABI remains unavailable', () {
    expect(OmniVisionBindings.tryLoad(DynamicLibrary.open(disabled!)), isNull);
  }, skip: disabled == null ? 'Native fixture not supplied' : false);
}
