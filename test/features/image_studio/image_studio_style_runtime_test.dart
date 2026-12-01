import 'package:ai_orchestrator/features/image_studio/image_studio_style.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_local_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('free mode leaves the instruction unchanged', () {
    expect(ImageStudioStyle.free.apply('A watercolor cat'), 'A watercolor cat');
    expect(ImageStudioStyle.free.photographicQuality, false);
  });

  test('style conversion is bidirectional and uses stronger default editing', () {
    expect(ImageStudioStyle.photoToCartoon.apply('Make a cartoon'),
        contains('cartoon illustration'));
    expect(ImageStudioStyle.illustrationToPhoto.apply('Render a hero'),
        contains('realistic human or creature'));
    expect(ImageStudioStyle.illustrationToPhoto.photographicQuality, true);
    expect(ImageStudioStyle.photoToCartoon.photographicQuality, false);
    expect(ImageStudioStyle.photoToCartoon.editStrength,
        greaterThan(ImageStudioStyle.photographic.editStrength));
  });

  test('game assets retain user prompt and add optional guidance', () {
    expect(ImageStudioStyle.gameCharacter.apply('A knight'),
        startsWith('A knight,'));
    expect(ImageStudioStyle.spriteSheet.apply('A sheep walking'),
        contains('uniform grid'));
  });

  test('desktop runtime passes data as separate command arguments', () {
    final args = ImageStudioLocalRuntime.arguments(
      model: '/local models/character.gguf', output: '/tmp/image.png',
      prompt: 'A cat & a dog', negativePrompt: 'blur', width: 512,
      height: 768, strength: 0.3, source: '/tmp/source.png',
      mask: '/tmp/mask.png', seed: 42,
    );
    expect(args[args.indexOf('-m') + 1], '/local models/character.gguf');
    expect(args[args.indexOf('-p') + 1], 'A cat & a dog');
    expect(args[args.indexOf('-i') + 1], '/tmp/source.png');
    expect(args[args.indexOf('--mask') + 1], '/tmp/mask.png');
    expect(args[args.indexOf('--strength') + 1], '0.3');
    expect(args[args.indexOf('--seed') + 1], '42');
  });

  test('text generation has no input file or edit strength argument', () {
    final args = ImageStudioLocalRuntime.arguments(
      model: '/models/test.safetensors', output: '/tmp/image.png',
      prompt: 'A forest', negativePrompt: '', width: 512,
      height: 512, strength: 0.55,
    );
    expect(args, isNot(contains('-i')));
    expect(args, isNot(contains('--mask')));
    expect(args, isNot(contains('--strength')));
  });

  test('mask cannot be provided without source', () {
    expect(() => ImageStudioLocalRuntime.arguments(
      model: '/models/test.safetensors', output: '/tmp/image.png',
      prompt: 'A forest', negativePrompt: '', width: 512,
      height: 512, strength: 0.55, mask: '/tmp/mask.png',
    ), throwsFormatException);
  });
}
