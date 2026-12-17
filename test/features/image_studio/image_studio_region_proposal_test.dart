import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_region_proposal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts explicit recoloring of main subject in four languages', () {
    for (final prompt in [
      'Make the main subject blue.',
      'Rendi il soggetto principale blu',
      'Peins le sujet en bleu',
      'Pinta el objeto principal de azul',
    ]) {
      expect(ImageStudioRegionProposal.requestsMainSubject(prompt), isTrue);
    }
    for (final prompt in [
      'Make it blue',
      'Make the shirt red',
      'Make the subject red sleeves',
      'Make the subject blue and remove the background',
      'Make the main subject blue then crop',
      'Improve the entire photo',
      'Cambia due aree in blu',
    ]) {
      expect(ImageStudioRegionProposal.requestsMainSubject(prompt), isFalse);
    }
  });

  test('proposes only a compact foreground on a uniform border', () {
    final rgba = _fixture((x, y) => x >= 18 && x < 42 && y >= 16 && y < 44);
    final box = ImageStudioRegionProposal.locate(rgba, 64, 64);
    expect(box, (left: 17, top: 15, right: 43, bottom: 45));
    expect(
      (box!.right - box.left) * (box.bottom - box.top),
      lessThan(64 * 64 ~/ 2),
    );
  });

  test('declines empty, multiple, touching and near full-frame subjects', () {
    final examples = <bool Function(int, int)>[
      (x, y) => false,
      (x, y) => y > 18 && y < 44 && ((x > 7 && x < 23) || (x > 37 && x < 54)),
      (x, y) => x < 21 && y > 7 && y < 45,
      (x, y) => x > 2 && x < 62 && y > 2 && y < 62,
    ];
    for (final example in examples) {
      expect(
        ImageStudioRegionProposal.locate(_fixture(example), 64, 64),
        isNull,
      );
    }
    final transparent = _fixture((x, y) => false)..[3] = 0;
    expect(ImageStudioRegionProposal.locate(transparent, 64, 64), isNull);
    expect(ImageStudioRegionProposal.locate(Uint8List(3), 64, 64), isNull);
  });
}

Uint8List _fixture(bool Function(int, int) foreground) {
  final pixels = Uint8List(64 * 64 * 4);
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < 64; x++) {
      final i = (y * 64 + x) * 4;
      pixels.setAll(
        i,
        foreground(x, y) ? [132, 66, 49, 255] : [240, 240, 240, 255],
      );
    }
  }
  return pixels;
}
