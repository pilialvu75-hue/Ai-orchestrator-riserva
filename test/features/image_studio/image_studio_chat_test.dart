import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_chat.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';

void main() {
  test('explicit generation in supported languages', () {
    for (final prompt in [
      'Crea una fotografia di un castello',
      'Generate an image of a forest',
      'Dessine un personnage',
      'Genera una imagen de un gato',
    ]) {
      expect(ImageChatIntent.parse(prompt, hasReference: false)?.action,
          ImageChatAction.create, reason: prompt);
    }
  });
  test('questions and unrelated requests remain ordinary chat', () {
    for (final prompt in [
      'Come posso creare una foto?',
      'Crea un programma in Dart',
      'Aggiungi 2 + 2',
      'Cambia il codice',
      'What is a photograph?',
      'Modifica questo documento',
    ]) {
      expect(ImageChatIntent.parse(prompt, hasReference: true), isNull,
          reason: prompt);
    }
  });
  test('reference commands support local raster operations', () {
    expect(ImageChatIntent.parse('Ruota a destra', hasReference: true)?.raster,
        ImageStudioRasterOperation.rotateRight);
    expect(ImageChatIntent.parse('Specchia la foto', hasReference: true)?.raster,
        ImageStudioRasterOperation.mirror);
    expect(ImageChatIntent.parse('Aumenta esposizione', hasReference: true)?.raster,
        ImageStudioRasterOperation.brighten);
    expect(ImageChatIntent.parse('Ruota a destra', hasReference: false), isNull);
  });
  test('edits require a reference or an explicit visual command', () {
    expect(ImageChatIntent.parse('Aggiungi la barba', hasReference: true)?.action,
        ImageChatAction.edit);
    expect(ImageChatIntent.parse('Aggiungi la barba', hasReference: false), isNull);
    expect(ImageChatIntent.parse('Trasforma questa foto in cartoon',
        hasReference: true)?.action, ImageChatAction.edit);
  });
  test('missing reference never yields a pretend image', () async {
    final job = ImageStudioChatJob();
    addTearDown(job.close);
    await expectLater(
      job.run(const ImageChatIntent(ImageChatAction.edit), 'Modifica foto'),
      throwsStateError,
    );
  });
}
