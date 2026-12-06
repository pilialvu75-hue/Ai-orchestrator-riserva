import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/features/image_studio/image_studio_local_runtime.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<Uint8List> _pixels(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  try {
    expect(image.width, 256);
    expect(image.height, 256);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    codec.dispose();
  }
}

// Explicit real networking only for the opt-in installation acceptance phase.
// Flutter's default test HTTP override returns synthetic 400 responses.
class _RealInstallHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final phase = Platform.environment['AIVEXUS_IMAGE_NATIVE_SMOKE'];
  final root = Platform.environment['AIVEXUS_IMAGE_SMOKE_ROOT'];

  test('managed setup downloads and verifies real native assets', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final setup = ImageStudioSetup(managedRoot: Directory(root!));
      try {
        final installed = await setup.install((_, __, ___) {}, preferGpu: false);
        expect(File(installed.executable).existsSync(), true);
        expect(await File(installed.model).length(), greaterThan(1024 * 1024 * 1024));
        expect((await setup.discover())?.model, installed.model);
      } finally {
        setup.close();
      }
    }, _RealInstallHttp());
  }, skip: phase != 'install' || root == null || !Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 25)));

  test('native runtime creates and actually modifies raster image', () async {
    final setup = ImageStudioSetup(managedRoot: Directory(root!));
    addTearDown(setup.close);
    // Only discovery; never download or call a cloud provider in this phase.
    final discovered = await setup.discover();
    expect(discovered, isNotNull);
    final installed = discovered!;
    final runtime = ImageStudioLocalRuntime();
    addTearDown(runtime.close);
    final original = await runtime.generate(
      executable: installed.executable, model: installed.model,
      prompt: 'A blue ceramic mug on a white table, photograph',
      negativePrompt: '', photographic: true, width: 256, height: 256,
      strength: 0.3, steps: 8, seed: 42,
    );
    final modified = await runtime.generate(
      executable: installed.executable, model: installed.model,
      prompt: 'A green ceramic mug on a white table, photograph',
      negativePrompt: '', photographic: true, width: 256, height: 256,
      strength: 0.7, source: original, steps: 8, seed: 42,
    );
    final originalPixels = await _pixels(original);
    final modifiedPixels = await _pixels(modified);
    var changed = 0;
    for (var i = 0; i < originalPixels.length; i += 4) {
      if ((originalPixels[i] - modifiedPixels[i]).abs() > 5 ||
          (originalPixels[i + 1] - modifiedPixels[i + 1]).abs() > 5 ||
          (originalPixels[i + 2] - modifiedPixels[i + 2]).abs() > 5) changed++;
    }
    expect(changed, greaterThan(256 * 256 * 0.01));
    final evidence = Directory(p.join(root!, 'evidence'));
    await evidence.create(recursive: true);
    await File(p.join(evidence.path, 'original.png')).writeAsBytes(original);
    await File(p.join(evidence.path, 'edited.png')).writeAsBytes(modified);
  }, skip: phase != 'offline' || root == null || !Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 35)));
}
