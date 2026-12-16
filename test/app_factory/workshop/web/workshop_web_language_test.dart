import 'package:ai_orchestrator/app_factory/workshop/workshop_checkpoint_store.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_broker.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_shell.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Web language setting is independent and persists across reopening',
      () async {
    SharedPreferences.setMockInitialValues(
      <String, Object>{WorkshopWebLanguage.storageKey: 'fr'},
    );
    final original = await WorkshopWebLanguage.open();
    expect(original.code, 'fr');
    expect(original.text('Nuovo progetto'), 'Nouveau projet');
    expect(original.replyLanguageName, 'français');
    await original.select('es');
    final reopened = await WorkshopWebLanguage.open();
    expect(reopened.code, 'es');
    expect(reopened.text('Nuovo progetto'), 'Nuevo proyecto');
    expect(reopened.replyLanguageName, 'español');
  });

  test('Web language rejects unsupported settings safely', () {
    final selected = WorkshopWebLanguage(initialCode: 'xx');
    expect(selected.code, 'it');
    expect(WorkshopWebLanguage.normalize('FR'), 'fr');
    expect(selected.text('Nuovo progetto'), 'Nuovo progetto');
  });

  testWidgets('Web Status instantly follows selected locale without a network call',
      (tester) async {
    final language = WorkshopWebLanguage(initialCode: 'it');
    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopWebLanguageScope(
          language: language,
          child: WorkshopWebShell(
            checkpointStore: Future<WorkshopCheckpointStore>.value(
              InMemoryWorkshopCheckpointStore(),
            ),
            cloudHealth: Future<WorkshopWebCloudBrokerHealth>.value(
              const WorkshopWebCloudBrokerHealth(
                capabilities:
                    WorkshopWebCloudBrokerHealth.requiredWorkshopCapabilities,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Stato servizi'), findsOneWidget);
    expect(find.text('Esecuzione Cloud / AUTO'), findsOneWidget);

    await language.select('fr');
    await tester.pumpAndSettle();
    expect(find.text('État des services'), findsOneWidget);
    expect(find.text('Exécution Cloud / AUTO'), findsOneWidget);

    await language.select('es');
    await tester.pumpAndSettle();
    expect(find.text('Estado de los servicios'), findsOneWidget);
    expect(find.text('Inferencia Cloud / AUTO'), findsOneWidget);
  });
  test('Image Studio image adjustments and failures are translated in all locales', () {
    const commands = [
      'schiarisci la foto', 'scurisci la foto', 'ruota a destra',
      'ruota a sinistra', 'specchia orizzontalmente',
      'ridimensiona a 1024 px',
    ];
    for (final code in ['fr', 'en', 'es']) {
      final language = WorkshopWebLanguage(initialCode: code);
      for (final command in commands) {
        expect(language.text(command), isNot(command),
          reason: '$code missing Image Studio command: $command');
      }
      expect(language.text('Elaborare la foto con Cloudflare?'),
        isNot('Elaborare la foto con Cloudflare?'));
      const disabled = 'La modifica generativa gratuita è disattivata.';
      const providerFailed =
          'Workers AI non ha completato la modifica. La foto è stata conservata.';
      expect(language.text(disabled), isNot(disabled));
      expect(language.text(providerFailed), isNot(providerFailed));
    }
  });

  testWidgets('Image Studio page changes language without reloading or uploading',
      (tester) async {
    final language = WorkshopWebLanguage(initialCode: 'fr');
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language, child: const WorkshopWebImagePage(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Studio photo'), findsOneWidget);
    expect(find.text('Importer une photo'), findsOneWidget);

    await language.select('en');
    await tester.pump();
    expect(find.text('Image Studio'), findsOneWidget);
    expect(find.text('Upload photo'), findsOneWidget);

    await language.select('es');
    await tester.pump();
    expect(find.text('Estudio de imágenes'), findsOneWidget);
    expect(find.text('Subir foto'), findsOneWidget);
  });
  test('Web Counter actions and terminal states are translated in all locales', () {
    const keys = [
      'Contatore Web', 'Prepara proposta', 'Approva proposta',
      'Prenota esecuzione', 'Avvia il contatore', 'Controlla il runner',
      'Proposta pronta per l’approvazione', 'Proposta approvata',
      'Esecuzione prenotata', 'Invio al runner in corso',
      'Runner GitHub in attesa o in esecuzione', 'Esecuzione in corso',
      'Esecuzione da verificare', 'Esecuzione non riuscita',
      'Esecuzione completata',
      'Operazione non completata. Controlla la sessione e riprova.',
    ];
    for (final code in ['fr', 'en', 'es']) {
      final language = WorkshopWebLanguage(initialCode: code);
      for (final key in keys) {
        expect(language.text(key), isNot(key),
          reason: '$code missing Web Counter translation: $key');
      }
    }
  });

}
