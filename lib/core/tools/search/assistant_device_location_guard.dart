/// No device-position source is wired into the local Assistant. Answer only
/// direct GPS requests (or an unambiguous stand-alone position question)
/// without pretending that a time zone, a model answer or user-supplied
/// location is independently verified GPS evidence.
abstract final class AssistantDeviceLocationGuard {
  static String? answer(String prompt, {required bool hasConversation}) {
    final value = prompt
        .trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'^¿'), '')
        .replaceFirst(RegExp(r'[?!.]+$'), '')
        .trim();
    final italianGps = RegExp(
        r"^(?:coordinate gps|quali sono le mie coordinate gps|qual è la mia posizione gps|qual e' la mia posizione gps)$");
    final frenchGps = RegExp(
        r"^(?:quelles sont mes coordonnées gps|quelle est ma position gps|mes coordonnées gps)$");
    final englishGps = RegExp(
        r"^(?:what are my gps coordinates|what is my gps location|my gps coordinates)$");
    final spanishGps = RegExp(
        r"^(?:cuáles son mis coordenadas gps|cuál es mi ubicación gps|mis coordenadas gps)$");
    // Bare "where are we?" can refer to progress, a story or prior context.
    // In a conversation don't replace its ordinary answer with a GPS refusal.
    final italian = !hasConversation &&
        RegExp(r'^(?:dove siamo esattamente|dove mi trovo esattamente)$')
            .hasMatch(value);
    final french = !hasConversation &&
        RegExp(r'^(?:où suis-je exactement|où sommes-nous exactement)$')
            .hasMatch(value);
    final english = !hasConversation &&
        RegExp(r'^(?:where am i exactly|where are we exactly)$')
            .hasMatch(value);
    final spanish = !hasConversation &&
        RegExp(r'^(?:dónde estoy exactamente|dónde estamos exactamente)$')
            .hasMatch(value);
    if (italian || italianGps.hasMatch(value)) {
      return 'Non posso verificare la tua posizione GPS attuale dal dispositivo.';
    }
    if (french || frenchGps.hasMatch(value)) {
      return 'Je ne peux pas vérifier ta position GPS actuelle depuis cet appareil.';
    }
    if (english || englishGps.hasMatch(value)) {
      return 'I cannot verify your current GPS location from this device.';
    }
    if (spanish || spanishGps.hasMatch(value)) {
      return 'No puedo verificar tu ubicación GPS actual desde este dispositivo.';
    }
    return null;
  }
}
