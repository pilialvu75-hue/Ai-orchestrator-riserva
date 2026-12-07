import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Image Studio upload and title follow IT FR EN ES without inference',
      (tester) async {
    final language = WorkshopWebLanguage(initialCode: 'it');
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language, child: const WorkshopWebImagePage(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Carica fotografia'), findsOneWidget);
    for (final (code, title, upload) in [
      ('fr', 'Atelier images', 'Importer une photo'),
      ('en', 'Image Studio', 'Upload photo'),
      ('es', 'Estudio de imágenes', 'Subir foto'),
    ]) {
      await language.select(code);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.text(upload), findsOneWidget);
      expect(find.text('Carica fotografia'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    language.dispose();
  });

  test('Every Image Studio raster action has an accessible translation', () {
    const commands = [
      'schiarisci la foto',
      'scurisci la foto',
      'ruota a destra',
      'ruota a sinistra',
      'specchia orizzontalmente',
      'ridimensiona a 1024 px',
    ];
    for (final code in ['fr', 'en', 'es']) {
      final language = WorkshopWebLanguage(initialCode: code);
      for (final command in commands) {
        expect(language.text(command), isNot(command),
          reason: '$code lacks translation for $command');
      }
    }
  });
  test('Primary drawer and native runner notice have FR EN ES translations', () {
    const labels = [
      'I miei progetti',
      'Nuovo progetto',
      'Stato servizi',
      'Genera applicazione',
      'Contatore Web',
      'Self-Test Cloud',
      'Scelta modello',
      'Diagnostica',
      'Gestione accessi',
      'Studio genera app Web. Per un eseguibile nativo serve un runner dedicato.',
    ];
    for (final code in ['fr', 'en', 'es']) {
      final language = WorkshopWebLanguage(initialCode: code);
      for (final label in labels) {
        expect(language.text(label), isNot(label),
          reason: '$code missing menu translation: $label');
      }
    }
  });

  test('App and Game project labels adapt to French and Spanish', () {
    final fr = WorkshopWebLanguage(initialCode: 'fr');
    final es = WorkshopWebLanguage(initialCode: 'es');
    expect(fr.text('App'), 'Appli');
    expect(fr.text('Game'), 'Jeu');
    expect(es.text('App'), 'Aplicación');
    expect(es.text('Game'), 'Juego');
  });

}
