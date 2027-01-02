import 'package:ai_orchestrator/core/tools/search/assistant_device_location_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'mixed, quoted, weather, travel and educational requests remain ordinary',
      () {
    for (final prompt in [
      'Traduci: dove siamo esattamente?',
      'Coordinate GPS di Roma?',
      'Sono a Roma: dove siamo esattamente?',
      'Mostrami come ottenere le coordinate GPS in Dart',
      'Where am I exactly in this book?',
      'What are my GPS coordinates and the weather?',
      'Quelle est la position GPS de Paris ?',
      '¿Dónde estoy exactamente en el proyecto?',
      'Che ore sono?',
      'Meteo a Roma',
      'Indicazioni per Roma',
    ]) {
      expect(
          AssistantDeviceLocationGuard.answer(prompt, hasConversation: false),
          isNull,
          reason: prompt);
    }
  });
  test(
      'ambiguous stand-alone questions with conversation history do not override it',
      () {
    for (final prompt in [
      'dove siamo esattamente?',
      'Où suis-je exactement ?',
      'Where are we exactly?',
      '¿Dónde estoy exactamente?'
    ]) {
      expect(AssistantDeviceLocationGuard.answer(prompt, hasConversation: true),
          isNull);
    }
  });
}
