import 'assistant_web_search_policy.dart';

/// Conservative admission, not a proof of absence of personal information.
/// Automatic transport also requires a separately enabled user preference.
/// Never supply system prompts, generated drafts or retrieved documents here.
abstract final class AssistantPublicQueryPolicy {
  static final _privateSignals = RegExp(
    r"\b(?:mio|mia|miei|mie|nostro|nostra|miei|io|me|mi|"
    r"my|mine|our|ours|me|mon|ma|mes|notre|nos|moi|"
    r"mi|mis|nuestro|nuestra|contrase[ñn]a|password|token|secret|"
    r"segreto|privat[oaie]|private|confidential|confidenziale|"
    r"adresse|indirizzo|address|direccion|d[ií]recci[oó]n|"
    r"iban|email|e-mail|telefono|phone|t[eé]l[eé]phone|"
    r"diagnos[ei]|diagnosis|malattia|disease|patient|paziente)\b",
    caseSensitive: false, unicode: true,
  );
  static final _factualQuestion = RegExp(
    r"^(?:chi|che cosa|cos[’']?[eè]|cosa|quale|quali|qual|quando|dove|"
    r"quanto|quanta|quanti|quante|come funziona|perch[eé]|"
    r"who|what|when|where|which|why|how many|how much|how does|"
    r"qui|quel|quelle|quels|quelles|quand|o[uù]|combien|pourquoi|"
    r"qu[’']est-ce|comment fonctionne|"
    r"qui[eé]n|qu[eé]|cu[aá]l|cu[aá]les|cu[aá]ndo|d[oó]nde|"
    r"cu[aá]nt[oa]s?|por qu[eé]|c[oó]mo funciona)\b",
    caseSensitive: false, unicode: true,
  );

  static String? admit(String originalQuestion, {bool allowTopicFragment = false}) {
    if (AssistantWebSearchPolicy.isExplicitlyOfflineRequest(originalQuestion)) return null;
    // Canonicalization must never turn a previously rejected question into
    // an approved public query. Require both the legacy and final shapes to
    // satisfy the exact existing admission test and limits.
    final legacy = AssistantWebSearchPolicy.extractLegacyQuery(originalQuestion).trim();
    if (!_allowsQuery(legacy, allowTopicFragment)) return null;
    final query = AssistantWebSearchPolicy.extractQuery(originalQuestion).trim();
    return _allowsQuery(query, allowTopicFragment) ? query : null;
  }

  static bool _allowsQuery(String query, bool allowTopicFragment) {
    if (query.length < 8 || query.length > 200 ||
        _privateSignals.hasMatch(query) ||
        // Reject links, email addresses, code, quoting, line breaks, and
        // numeric identifiers (dates with at most four consecutive digits
        // remain usable). Unknown/mixed inputs fail closed.
        !RegExp(r"^[\p{L}\p{M}\p{N} .,'’?!¿¡:°-]+$", unicode: true).hasMatch(query) ||
        RegExp(r'\d{5,}|(?:\d[ .-]?){8,}|\bhttps?\b',
          caseSensitive: false).hasMatch(query)) {
      return false;
    }
    if (!allowTopicFragment && !_factualQuestion.hasMatch(query) &&
        !AssistantWebSearchPolicy.requiresFreshEvidence(query)) return false;
    return true;
  }
}
