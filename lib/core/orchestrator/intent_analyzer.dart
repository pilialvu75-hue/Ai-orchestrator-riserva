import 'package:ai_orchestrator/core/orchestrator/task_type.dart';

/// Deterministic, keyword-based intent classifier.
///
/// No NLP models are used — purely rule-based matching to avoid
/// false positives. Web search keywords require context validation
/// to avoid intercepting legitimate chat messages like
/// "cerca di spiegarmi" or "cerca un esempio".
class IntentAnalyzer {
  const IntentAnalyzer();

  // Device actions are explicit imperatives, not verbs inside ordinary chat.
  // In Italian, 'si chiama' describes someone's name and must stay chat.
  static final RegExp _deviceCommand = RegExp(
    r'^\s*(?:(?:per favore|per piacere|please)\s+)?'
    r'(?:apri|chiama|lancia)\b',
    caseSensitive: false,
  );

  // Plan/coding bypass ordinary conversational inference, so a word appearing
  // inside the topic (e.g. "spiegami questo script") is not enough. Match a
  // direct action near the beginning, after a supported polite/request prefix.
  static const _politePrefix =
      r'^\s*(?:(?:per favore|per piacere|please)\s*[,;]?\s*)?';
  static const _requestPrefix =
      r'(?:(?:puoi|potresti|mi|can you|could you|would you|vorrei che tu)'
      r'\s+)?';

  static final _planRequest = RegExp(
    _politePrefix + '(?:' + _requestPrefix +
    r'(?:pianifica|pianificare|pianificassi|decomponi|decomporre|'
    r'decomponessi|orchestrate)\b|'
    r'(?:ho bisogno di|voglio|vorrei|mi serve|prepara|fammi)\s+'
    r'(?:(?:una|la)\s+)?(?:pianificazione|orchestrazione)\b)',
    caseSensitive: false,
  );

  static final _codingRequest = RegExp(
    _politePrefix + _requestPrefix + '(?:'
    r'(?:implementa|implement|implementare|implementassi|refactor|refactora|'
    r'debug|debugga|debuggare)\b(?!\s+(?:è|significa|vuol dire|is|means)\b)|'
    r'(?:scrivi|scrivere|genera|generare|crea|creare|write|generate|'
    r'create|écris|écrire|escribe|escribir)\s+'
    r'(?:(?:del|il|un|uno|lo|a|the|le)\s+)?(?:codice|code|script)\b|'
    r'(?:fai|fare|do|make)\s+(?:(?:un|uno|il|lo|a|the)\s+)?'
    r'(?:debug|bugfix|refactoring|refactor)\b)',
    caseSensitive: false,
  );

  /// Keyword che da SOLE indicano con certezza una ricerca web.
  /// Non ambigue: nessun uso comune in chat normale.
  static const Set<String> _unambiguousWebKeywords = {
    'googla', 'google', 'cercami', 'trovami',
    'notizie', 'news', 'aggiornamenti',
  };

  /// Keyword ambigue che indicano web search SOLO se seguite da
  /// oggetto di ricerca, non da verbo/congiunzione.
  /// Es: "cerca orange road" → web, "cerca di spiegarmi" → chat.
  static const Set<String> _ambiguousWebKeywords = {
    'cerca', 'search', 'find', 'internet', 'online', 'web',
  };

  /// Parole che dopo una keyword ambigua indicano chat, NON web search.
  /// Es: "cerca DI", "cerca UN MODO", "search FOR AN EXAMPLE".
  static const Set<String> _chatContinuations = {
    'di', 'un', 'una', 'il', 'la', 'lo', 'gli', 'le', 'of',
    'a', 'an', 'the', 'to', 'for', 'modo', 'come', 'se',
    'qualcosa', 'qualcuno', 'che',
  };

  TaskType analyze(String input) {
    final tokens = input.toLowerCase().split(RegExp(r'\s+'));

    if (_deviceCommand.hasMatch(input)) return TaskType.command;
    if (_planRequest.hasMatch(input)) return TaskType.plan;
    if (_codingRequest.hasMatch(input)) return TaskType.coding;
    if (_isWebSearch(tokens)) return TaskType.webSearch;

    return TaskType.chat;
  }

  bool _isWebSearch(List<String> tokens) {
    // Keyword non ambigue: bastano da sole
    if (tokens.any(_unambiguousWebKeywords.contains)) return true;

    // Keyword ambigue: servono controlli contestuali
    for (var i = 0; i < tokens.length; i++) {
      if (!_ambiguousWebKeywords.contains(tokens[i])) continue;

      // Se è l'ultimo token → probabile web ("cerca in internet")
      if (i == tokens.length - 1) return true;

      final next = tokens[i + 1];

      // "cerca di", "search for an", "find a way" → chat
      if (_chatContinuations.contains(next)) continue;

      // "cerca in internet", "search online" → web
      if (_ambiguousWebKeywords.contains(next)) return true;

      // "cerca [oggetto specifico]" → web
      // Il token successivo è un nome/oggetto, non una congiunzione
      return true;
    }

    return false;
  }
}
