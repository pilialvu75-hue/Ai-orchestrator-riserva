import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_edit_mask.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('two disjoint targets change, all other pixels are byte-identical', () {
    final original = Uint8List.fromList(List.generate(24, (i) => i + 1));
    final edited = Uint8List.fromList(List.generate(24, (i) => 255 - i));
    final result = ImageStudioEditMask.composite(
      original: original,
      edited: edited,
      coverage: Uint8List.fromList([0, 255, 0, 0, 255, 0]),
      width: 3,
      height: 2,
    );
    for (var i = 0; i < 6; i++) {
      final source = i == 1 || i == 4 ? edited : original;
      expect(result.sublist(i * 4, i * 4 + 4), source.sublist(i * 4, i * 4 + 4));
    }
    expect(original, List.generate(24, (i) => i + 1));
  });

  test('feathering is contained in the mask', () {
    final result = ImageStudioEditMask.composite(
      original: Uint8List.fromList([0, 40, 80, 255, 10, 20, 30, 255]),
      edited: Uint8List.fromList([200, 140, 180, 255, 255, 255, 255, 255]),
      coverage: Uint8List.fromList([128, 0]),
      width: 2,
      height: 1,
    );
    expect(result, [100, 90, 130, 255, 10, 20, 30, 255]);
  });

  test('unregistered coverage is rejected instead of changing the photo', () {
    expect(
      () => ImageStudioEditMask.composite(
        original: Uint8List(16),
        edited: Uint8List(16),
        coverage: Uint8List(3),
        width: 2,
        height: 2,
      ),
      throwsFormatException,
    );
  });
}
