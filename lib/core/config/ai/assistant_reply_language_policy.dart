/// A lightweight language hint for ordinary Assistant turns.
///
/// The UI locale and the language of the previous response must not override
/// an unambiguous new user message. Ambiguous messages add no hint and remain
/// governed by the configured system prompt.
abstract final class AssistantReplyLanguagePolicy {
  static const Map<String, Set<String>> _signals = <String, Set<String>>{
    'Italian': <String>{
      'ciao', 'sono', 'come', 'chiamo', 'chiama', 'vorrei', 'sapere',
      'mio', 'amico', 'alto', 'anni', 'perché', 'cosa', 'posso',
      'italiano', 'grazie', 'questa', 'questo', 'rispondi',
    },
    'French': <String>{
      'bonjour', 'comment', 'mon', 'pote', "s'appelle", 'suis', 'est',
      'résultat', 'championnat', 'votre', 'prénom', 'peux',
      'pouvez', 'vous', 'merci', 'français', 'quelle',
      'vont', 'ensemble', 'dans', 'prochain', 'prochaine', 'épisode',
      'episode', 'saison', 'personnages', 'épisodes',
    },
    'English': <String>{
      'hello', 'what', 'how', 'my', 'name', 'friend', 'please',
      'can', 'you', 'your', 'this', 'the', 'thanks', 'english',
      'where', 'why', 'tell',
    },
    'Spanish': <String>{
      'hola', 'cómo', 'llamo', 'amigo', 'nombre', 'gracias',
      'español', 'puedes', 'quiero', 'qué', 'dónde', 'puedo', 'soy',
    },
  };

  // Whole-turn matches keep quoted text and mixed greetings as ordinary data.
  // Hints apply only to this response and are never persisted.
  static const Map<String, String> _shortTurns = <String, String>{
    'ciao': 'Italian',
    'bonjour': 'French',
    'hello': 'English',
    'hola': 'Spanish',
    'parlami in italiano': 'Italian',
    'rispondi in italiano': 'Italian',
    'reply in italian': 'Italian',
    'réponds en italien': 'Italian',
    'responde en italiano': 'Italian',
    'parlami in inglese': 'English',
    'rispondi in inglese': 'English',
    'reply in english': 'English',
    'réponds en anglais': 'English',
    'responde en inglés': 'English',
    'parlami in francese': 'French',
    'rispondi in francese': 'French',
    'reply in french': 'French',
    'réponds en français': 'French',
    'responde en francés': 'French',
    'parlami in spagnolo': 'Spanish',
    'rispondi in spagnolo': 'Spanish',
    'reply in spanish': 'Spanish',
    'réponds en espagnol': 'Spanish',
    'responde en español': 'Spanish',
  };

  // A complete, short Italian named-person statement is unambiguous even
  // when the vocabulary scorer sees only "alto". Keep these patterns bounded
  // to the reviewed relational-memory phrases; do not guess on a single word.
  static final RegExp _shortItalianNamedStatement = RegExp(
    r"^(?:[\p{L}\p{M}'’-]+\s+è\s+alto|"
    r"non\s+[\p{L}\p{M}'’-]+\s*,\s*[\p{L}\p{M}'’-]+\s+è\s+alto)$",
    unicode: true,
    caseSensitive: false,
  );

  /// Returns null when a message is too short or mixed to classify safely.
  static String? detect(String userPrompt) {
    final text = userPrompt.trim().toLowerCase();
    if (text.isEmpty) return null;
    final wholeTurn = text.replaceAll(RegExp(r'[.!?]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ').trim();
    final explicitLanguage = _shortTurns[wholeTurn];
    if (explicitLanguage != null) return explicitLanguage;
    if (_shortItalianNamedStatement.hasMatch(wholeTurn)) return 'Italian';
    // Short Italian stadium searches can lack the words used by the
    // general multilingual scoring heuristic.
    if (wholeTurn.startsWith('stadio del ') ||
        wholeTurn.startsWith('stadio della ') ||
        wholeTurn.startsWith('stadio di ')) {
      return 'Italian';
    }
    // Paired quotation marks delimit cited data, not the narrator's
    // language. Ignore these spans only for scoring; the raw user message,
    // exact short-turn switches and apostrophes remain untouched.
    final narrator = text.replaceAll(
      RegExp(r'«[^»\r\n]*»|“[^”\r\n]*”|"(?:\\[^\r\n]|[^"\\\r\n])*"'),
      ' ',
    );
    if (narrator != text) {
      // Do not turn a mixed narrative plus an explicit existing language
      // command into a contradictory automatic hint. A payload-only quote
      // can leave an exact command; keep that command's existing target.
      final clauses = narrator.split(RegExp(r'[.!?:;]+'))
          .map((part) => part.trim().replaceAll(RegExp(r'\s+'), ' '))
          .where((part) => part.isNotEmpty).toList();
      final explicit = clauses.where((part) =>
          part.contains(' ') && _shortTurns.containsKey(part)).toList();
      if (explicit.isNotEmpty) {
        return clauses.length == 1 ? _shortTurns[explicit.single] : null;
      }
    }
    final words = RegExp(
      r"[\p{L}]+(?:['’][\p{L}]+)?",
      unicode: true,
    ).allMatches(narrator).map((match) => match.group(0)!).toList();
    if (words.isEmpty) return null;

    String? best;
    var bestScore = 1;
    var tied = false;
    for (final entry in _signals.entries) {
      final score = words.where(entry.value.contains).length;
      if (score > bestScore) {
        best = entry.key;
        bestScore = score;
        tied = false;
      } else if (score == bestScore && score > 1) {
        tied = true;
      }
    }
    return tied ? null : best;
  }

  static String withCurrentTurnHint({
    required String systemPrompt,
    required String userPrompt,
  }) {
    final language = detect(userPrompt);
    if (language == null) return systemPrompt;
    final baseHint = '$systemPrompt\n\nFor this response, write in $language. '
        'The latest user message determines the reply language, even when '
        'earlier messages used another language. Preserve proper names.';
    if (language == 'French') {
      return '$baseHint\n'
          'Réponds entièrement en français, dès le premier mot. '
          'Garde les noms propres, les citations littérales et le code. '
          'Ne prétends pas avoir vérifié une information sans preuve.';
    }
    if (language != 'Italian') return baseHint;
    // Small LOCAL models sometimes prefix otherwise-correct Italian answers
    // with an English acknowledgment. Reinforce the *whole* turn without
    // rewriting model output or changing the user's stored preferences.
    return '$baseHint\n'
        'Rispondi interamente in italiano, fin dalla prima parola. '
        'Anche le conferme brevi e le introduzioni devono essere in italiano, '
        'senza formule iniziali inglesi. '
        'Rispondi direttamente senza simulare turni User:, AI Orchestrator: '
        'o Assistant:. Non inventare date o eventi non verificati. '
        'Lascia invariati i nomi propri, le citazioni letterali e il codice.';
  }
}
