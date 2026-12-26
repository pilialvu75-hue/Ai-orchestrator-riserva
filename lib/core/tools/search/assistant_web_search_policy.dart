/// Deterministic Assistant policy for deciding when fresh public web context
/// should be requested before inference.
///
/// This policy is intentionally runtime-neutral: Local, Hybrid and Cloud can
/// all use the same decision without making Internet access a property of a
/// specific model/provider.
abstract final class AssistantWebSearchPolicy {
  /// Internal marker carried in the system prompt when a caller explicitly
  /// requires an offline-only turn. Local prompt composition recognizes it and
  /// must not expose the model to the web-search tool protocol for that turn.
  static const String offlineOnlyMarker =
      '[AI_ORCHESTRATOR_WEB_ACCESS_DISABLED_OFFLINE]';

  /// Respect explicit no-Internet instructions even when a message contains
  /// a public URL. Shared by deterministic link readers and Web search.
  static bool isExplicitlyOfflineRequest(String prompt) =>
      _explicitNoWebIntent(prompt.trim().toLowerCase());

  /// A leading explicit request to search, not a mere reference to the Web.
  static bool isExplicitSearchCommand(String prompt) =>
      !_explicitNoWebIntent(prompt.trim().toLowerCase()) &&
      _explicitSearchPrefix.hasMatch(prompt.trim());

  static final _explicitSearchPrefix = RegExp(
    r'^(?:cerca(?:mi)?|ricerca|search|look up|cherche|recherche|busca|buscar)\s+(?:su internet|in internet|sul web|online|the web|on the internet|en ligne|sur internet|sur le web|en internet)\b',
    caseSensitive: false,
  );

  static bool shouldSearch(String prompt) {
    final value = prompt.trim().toLowerCase();
    if (value.isEmpty) return false;

    if (_explicitNoWebIntent(value)) {
      return false;
    }

    // Explicit user-assigned variables are conversation-relative, not public facts.
    // Anchored forms leave mixed external-verification requests unchanged.
    if (_assignedValueRecall(value)) return false;

    return isExplicitSearchCommand(value) || _explicitWebIntent(value) ||
        requiresFreshEvidence(value) ||
        _shoppingIntent(value) ||
        _evidenceDrivenIntent(value);
  }



  /// Public facts that cannot be safely asserted without external evidence.
  /// This is a conservative baseline, not a complete semantic classifier.
  /// Explicit offline intent is handled separately by shouldSearch().
  static bool requiresFreshEvidence(String prompt) {
    final value = prompt.trim().toLowerCase();
    if (value.isEmpty || _assignedValueRecall(value)) return false;
    return _timeSensitiveIntent(value) ||
        isPresentOfficeHolderQuery(value) ||
        isSportsResultQuery(value) ||
        isSportsScheduleQuery(value) ||
        isUpcomingEpisodeQuery(value) ||
        _changingPublicFacts(value);
  }

  static bool _changingPublicFacts(String value) {
    final temporal = RegExp(
      r'\b(?:oggi|domani|stasera|ieri|attual[ei]|attualmente|ultim[oaie]|'
      r'today|tomorrow|tonight|yesterday|current|latest|recent|'
      r'aujourd.hui|demain|ce soir|actuel(?:le|les|s)?|derni[eè]r[es]+|'
      r'hoy|ma[ñn]ana|esta noche|actual(?:es)?|[úu]ltim[oa]s?)\b',
    );
    final subject = RegExp(
      r'\b(?:treni?|voli?|scioper[oi]|farmaci[ae]|apert[oi]|chius[oi]|'
      r'leggi?|normativ[ae]|regolament[oi]|elezion[ei]|sondagg[io]+|'
      r'concert[oi]|spettacol[oi]|cinema|film|software|driver|'
      r'vulnerabilit[aà]|sicurezza|disponibilit[aà]|offert[ae]|'
      r'trains?|flights?|strikes?|pharmac(?:y|ies)|open|closed|'
      r'laws?|regulations?|elections?|polls?|concerts?|movies?|'
      r'vulnerabilit(?:y|ies)|security|availability|'
      r'gr[eè]ves?|vols?|pharmacies?|ouvert(?:e|s|es)?|'
      r'lois?|r[eè]glements?|[ée]lections?|sondages?|'
      r'pel[ií]culas?|vuelos?|huelgas?|farmacias?|leyes|'
      r'reglamentos?|elecciones?|encuestas?|disponibilidad)\b',
      unicode: true,
    );
    return temporal.hasMatch(value) && subject.hasMatch(value);
  }

  /// A generic failure must not be presented as a verified factual answer.
  static String unavailableEvidenceMessage(String prompt) {
    if (isSportsScheduleQuery(prompt)) return unavailableScheduleMessage(prompt);
    final value = prompt.toLowerCase();
    if (RegExp(r'\b(?:qual[ei]?|chi|oggi|domani|quanto|prezzo|meteo|notizie|leggi|treni|voli|come|cosa)\b').hasMatch(value)) {
      return 'Non posso confermare questa informazione senza fonti aggiornate. La verifica Web non è disponibile.';
    }
    if (RegExp(r'\b(?:quel(?:le|les|s)?|qui|demain|aujourd.hui|combien|m[eé]t[eé]o|prix|lois)\b').hasMatch(value)) {
      return 'Je ne peux pas confirmer cette information sans sources à jour. La vérification Web est indisponible.';
    }
    if (RegExp(r'\b(?:qu[eé]|cu[aá]l|hoy|ma[ñn]ana|precio|noticias|leyes)\b').hasMatch(value)) {
      return 'No puedo confirmar esta información sin fuentes actualizadas. La verificación web no está disponible.';
    }
    return 'I cannot confirm this information without up-to-date sources. Web verification is unavailable.';
  }

  static bool _assignedValueRecall(String value) {
    final normalized = value.replaceAll('’', "'")
        .replaceAll(RegExp(r'\s+'), ' ');
    const variable = r'[a-z_][a-z0-9_]*';
    final patterns = <String>[
      r"^qual [èée] il valore (?:pi[uù] recente|attuale|ultimo) assegnato a " +
          variable + r" dall'utente[?.]?(?: rispondi solo con il numero\.?)?$",
      r'^what is the (?:latest|most recent|current) value assigned to ' +
          variable + r' by the user[?.]?$',
      r'^quelle est la (?:dernière valeur|valeur la plus récente|valeur actuelle) attribuée à ' +
          variable + r" par l'utilisateur[?.]?$",
      r'^cu[áa]l es el (?:último valor|valor más reciente|valor actual) asignado a ' +
          variable + r' por el usuario[?.]?$',
    ];
    return patterns.any((pattern) => RegExp(pattern).hasMatch(normalized));
  }

  /// Explicit verification of the preceding answer; not generic proofreading.
  static bool isAnswerVerification(String prompt) {
    final value = prompt.trim().toLowerCase().replaceAll('’', "'")
        .replaceAll(RegExp(r'[.!?]+$'), '').trim();
    return const <String>{
      'verifica la tua risposta', 'verifica questa risposta',
      'controlla le fonti della tua risposta',
      'fonti', 'le fonti', 'cita le tue fonti', 'cita le fonti',
      'dove hai preso queste informazioni',
      'dove hai preso queste informazioni, chi sono i personaggi in questione',
      'cite your sources', 'cite tes sources', 'cite vos sources',
      'cita tus fuentes',
      'sources', 'your sources', 'tes sources',
      'fuentes', 'las fuentes',
      'verify your answer', 'fact check your answer',
      'check the sources for your answer',
      'vérifie ta réponse', 'verifie ta reponse',
      'vérifie les sources de ta réponse',
      'verifica tu respuesta', 'verifica las fuentes de tu respuesta',
    }.contains(value);
  }

  /// Future episodes are changing public facts, not model-memory questions.
  static bool isUpcomingEpisodeQuery(String prompt) {
    final value = prompt.toLowerCase();
    final episode = RegExp(r'(?:^|[^\p{L}])(?:episod[ioei]|episodes?|épisodes?|cap[ií]tulos?)(?:$|[^\p{L}])', unicode: true);
    final future = RegExp(r'\b(?:prossim[oaie]|prochain(?:e|s|es)?|next|pr[oó]xim[oa])\b');
    return episode.hasMatch(value) && future.hasMatch(value);
  }

  /// Use the user's topic, never an assistant assertion as search evidence.
  static String? answerVerificationQuery(String prompt, String? previousUserPrompt) {
    if (!isAnswerVerification(prompt)) return null;
    final topic = previousUserPrompt?.trim();
    if (topic == null || topic.isEmpty || topic.length > 500 ||
        isAnswerVerification(topic) || _explicitNoWebIntent(topic.toLowerCase())) {
      return null;
    }
    return extractQuery(topic);
  }

  /// Fixtures are public time-dependent facts, including plural forms
  /// and relative-day questions in all supported Assistant languages.
  static bool isSportsScheduleQuery(String prompt) {
    final value = prompt.toLowerCase().replaceAll('’', "'");
    final sport = RegExp(
      r'\b(?:partit[ae]|match(?:es|s)?|gare?|incontr[oi]|football|calcio|'
      r'basket|basketball|tennis|rugby|serie [ab]|champions league|'
      r'partidos?|encuentros?|f[uú]tbol|ligue [12])\b',
    );
    final schedule = RegExp(
      r'\b(?:stasera|oggi|domani|ieri|stanotte|questa sera|'
      r'tonight|today|tomorrow|yesterday|this evening|'
      r'ce soir|aujourd.hui|demain|hier|'
      r'esta noche|hoy|ma[ñn]ana|ayer|'
      r'calendari[oi]|orari|schedule|fixtures|programme|horarios|'
      r'pr[óo]xim[oa]s?|prossim[aeio]|next|prochains?|prochaines?)\b',
    );
    return sport.hasMatch(value) && schedule.hasMatch(value);
  }

  /// Deterministic refusal to invent a current fixture when no evidence exists.
  static String unavailableScheduleMessage(String prompt) {
    final value = prompt.toLowerCase();
    if (RegExp(r'\b(?:quali|partit[ae]|stasera|oggi|domani|calcio)\b').hasMatch(value)) {
      return 'Non posso confermare le partite o gli orari senza fonti aggiornate. Riprova con la ricerca Web disponibile.';
    }
    if (RegExp(r'\b(?:quels?|quelles?|ce soir|demain|aujourd.hui)\b').hasMatch(value)) {
      return 'Je ne peux pas confirmer les matchs ou horaires sans sources à jour.';
    }
    if (RegExp(r'\b(?:partidos?|esta noche|hoy|ma[ñn]ana)\b').hasMatch(value)) {
      return 'No puedo confirmar los partidos ni los horarios sin fuentes actualizadas.';
    }
    return 'I cannot confirm the fixtures or times without up-to-date sources.';
  }

  /// Competition and match results need evidence, including historical scores
  /// in French. A generic request for the result of a calculation is not a
  /// sports lookup and must not trigger public Web access.
  static bool isSportsResultQuery(String prompt) {
    final value = prompt.toLowerCase().replaceAll('’', "'");
    final competition = RegExp(
      r'\b(?:mondial[ei]|world cup|champions league|olimpiadi|olympics|'
      r'torneo|tournament|campionato|championnat|championnats|championship|'
      r'super bowl|match|matches|partita|partido|liga|ligue|football)\b',
    );
    final result = RegExp(
      r'\b(?:vinto|vincitore|vincitrice|risultato|risultati|'
      r'résultat|résultats|resultat|resultats|'
      r'won|winner|winners|score|scores|results|'
      r'gagné|gagnant|ganador|resultado|resultados)\b',
    );
    return competition.hasMatch(value) && result.hasMatch(value);
  }

  /// Bare Web commands can refer to a prior user request in the same chat.
  static bool isContextualWebRequest(String prompt) {
    final normalized = prompt.trim().toLowerCase().replaceAll('’', "'")
        .replaceAll(RegExp(r'[.!?…]'), '')
        .replaceAll(RegExp(r'\s+'), ' ').trim();
    return const <String>{
      'recherche en internet',
      'recherche sur internet',
      'recherche sur le web',
      'cherche sur internet',
      'cherche sur le web',
      'cherche en ligne',
      'cerca su internet',
      'cerca in internet',
      'cerca sul web',
      'cerca online',
      'search on the internet',
      'search the web',
      'busca en internet',
    }.contains(normalized);
  }

  /// Short sports follow-ups may use only a preceding user match question.
  static bool isSportsResultFollowUp(String prompt) {
    final value = prompt.trim().toLowerCase().replaceAll('’', "'")
        .replaceAll(RegExp(r'[.?!…]+'), '').trim();
    return const <String>{
      "c'est quoi le résultat donc",
      "c'est quoi le résultat",
      "alors c'est quoi le résultat",
      'et le résultat',
      'quel est le score donc',
      'alors quel est le score',
      'quindi qual è il risultato',
      'e il risultato',
      'e il punteggio',
      "so what's the score",
      'what was the score then',
      'and the score',
      'y el resultado',
      'y cuál fue el resultado',
    }.contains(value);
  }

  static String? sportsResultFollowUpQuery(
    String userPrompt,
    String? precedingUserPrompt,
  ) {
    if (!isSportsResultFollowUp(userPrompt)) return null;
    final previous = precedingUserPrompt?.trim();
    if (previous == null || previous.isEmpty || previous.length > 300 ||
        previous.contains('\n') || previous.contains('\r') ||
        _explicitNoWebIntent(previous.toLowerCase().replaceAll('’', "'")) ||
        !isSportsResultQuery(previous)) {
      return null;
    }
    return extractQuery(previous);
  }

  /// Present-tense identity questions need fresh evidence even without "today".
  /// Explicit historical dates/ordinals remain ordinary knowledge questions.
  static bool isPresentOfficeHolderQuery(String prompt) {
    final value = prompt.toLowerCase().replaceAll('’', "'")
        .replaceAll('attualepresidente', 'attuale presidente');
    if (RegExp(r'\b(?:1[0-9]{3}|20[0-9]{2})\b').hasMatch(value) ||
        RegExp(r'\b(?:primo(?! ministro)|prima|first|premier(?! ministre)|première|primer|primero|primera|former|ex|era|stato|stata|was|était|fue)\b')
            .hasMatch(value)) {
      return false;
    }
    final identity = RegExp(
      r"(?:\bchi\s+(?:è|é|e'|e)|\bqual\s+(?:è|é|e'|e)|\bwho\s+is|\bqui\s+est|\bquién\s+es|\bquien\s+es)\s+",
    );
    final office = RegExp(
      r'\b(?:presidente|presidenti|presidents?|présidents?|présidente|sindaco|sindaca|mayor|maire|alcalde|alcaldesa|ceo|cancelliere|chancellor|primo ministro|prime minister|premier ministre)\b',
    );
    final recentList = RegExp(r'\b(?:ultim[ioae]|latest|last|current|recent|derniers?)\b').hasMatch(value);
    return (identity.hasMatch(value) || recentList) && office.hasMatch(value);
  }

  static bool _shoppingIntent(String value) {
    return RegExp(r'\b(?:cerca|cercami|cerco|trova|trovami|consigliami|find|search|cherche|busca)\b').hasMatch(value) &&
        RegExp(r'\b(?:offert[ae]|offera|scont[oi]|promozion[ei]|deals?|offers?)\b').hasMatch(value);
  }

  /// Returns true when a previous Assistant layer already supplied either live
  /// web evidence or an explicit best-effort failure marker.
  ///
  /// This prevents a Local model from re-emitting <search> after the
  /// Orchestrator (or the local tool recovery path) has already attempted the
  /// lookup for the same turn.
  static bool hasInjectedContext({
    required String prompt,
    String? systemPrompt,
  }) {
    // User text can quote these markers without carrying tool provenance.
    final combined = (systemPrompt ?? '').toLowerCase();
    return combined.contains('[internet search results]') ||
        combined.contains('[web search results]') ||
        combined.contains('[web search unavailable]') ||
        combined.contains('web search results:\n');
  }

  static bool isOfflineOnly(String? systemPrompt) {
    return systemPrompt?.contains(offlineOnlyMarker) ?? false;
  }

  static String applyOfflineOnlyMarker(String? systemPrompt) {
    final base = systemPrompt?.trim();
    if (base == null || base.isEmpty) {
      return offlineOnlyMarker;
    }
    if (base.contains(offlineOnlyMarker)) return base;
    return '$base\n\n$offlineOnlyMarker';
  }

  static String extractQuery(String prompt) {
    var query = prompt.trim();
    if (query.isEmpty) return query;

    // Use the same command boundary as isExplicitSearchCommand. The complete
    // modifier must be stripped before the generic verb, preserving case
    // and the original topic. Admission and consent still operate separately.
    final explicit = _explicitSearchPrefix.firstMatch(query);
    if (explicit != null &&
        RegExp(r'^[A-Za-z ]+$').hasMatch(explicit.group(0)!)) {
      // The intent regex accepts diverse whitespace; extraction must not
      // erase a delimiter that the existing public-query admission rejects.
      final topic = _asciiSeparatedTopic(query.substring(explicit.end));
      if (topic != null) {
        final command = explicit.group(0)!.toLowerCase();
        if ((command.startsWith('search') || command.startsWith('look up')) &&
            topic.toLowerCase().startsWith('for ')) {
          return _asciiSeparatedTopic(topic.substring(3)) ?? topic;
        }
        return topic;
      }
    }

    return extractLegacyQuery(query);
  }

  /// Original extraction retained for conservative public admission and the
  /// protected Hybrid reviewed query: do not expand either permission.
  static String extractLegacyQuery(String prompt) {
    final query = prompt.trim();
    if (query.isEmpty) return query;

    const prefixes = <String>[
      'cerca su internet ',
      'cerca in internet ',
      'cerca sul web ',
      'cerca online ',
      'cercami online ',
      'ricerca su internet ',
      'ricerca sul web ',
      'ricerca online ',
      'cerca ',
      'cercami ',
      'trovami ',
      'search the web for ',
      'search the web ',
      'search on the internet for ',
      'search on the internet ',
      'search online for ',
      'search for ',
      'search ',
      'look up online ',
      'look up ',
      'cherche en ligne ',
      'recherche en ligne ',
      'recherche sur internet ',
      'recherche en internet ',
      'recherche sur le web ',
      'cherche sur internet ',
      'cherche sur le web ',
      'cherche ',
      'busca online ',
      'busca en internet ',
      'buscar online ',
      'busca ',
      'buscar ',
    ];

    final lower = query.toLowerCase();
    for (final prefix in prefixes) {
      if (lower.startsWith(prefix)) {
        final stripped = query.substring(prefix.length).trim();
        if (stripped.isNotEmpty) return stripped;
      }
    }

    return query;
  }

  static String? _asciiSeparatedTopic(String suffix) {
    final topic = suffix.trimLeft();
    if (topic.isEmpty) return null;
    final separator = suffix.substring(0, suffix.length - topic.length);
    return separator.isNotEmpty && separator.codeUnits.every((unit) => unit == 0x20)
        ? topic
        : null;
  }

  static bool _explicitNoWebIntent(String value) {
    final normalized = value.replaceAll('’', "'");

    const phrases = <String>[
      // Italian.
      'non usare internet',
      'non usare il web',
      'non usare web',
      'non cercare online',
      'non cercare sul web',
      'non cercare su internet',
      'senza internet',
      'senza usare internet',
      'rispondi offline',
      'solo offline',

      // English.
      'do not use internet',
      "don't use internet",
      'do not use the web',
      "don't use the web",
      'do not search online',
      "don't search online",
      'do not search the web',
      "don't search the web",
      'without internet',
      'offline only',

      // French.
      "n'utilise pas internet",
      "n'utilise pas le web",
      'ne cherche pas en ligne',
      'ne cherche pas sur internet',
      'sans internet',
      'hors ligne uniquement',

      // Spanish.
      'no uses internet',
      'no uses la web',
      'no busques online',
      'no busques en internet',
      'no busques en la web',
      'sin internet',
      'solo sin conexión',
      'solo sin conexion',
    ];

    return phrases.any(normalized.contains);
  }

  /// A PDF's extracted text is untrusted. Only this *original user question*
  /// may grant limited permission to search the public web, and it must be
  /// short and explicitly ask for a search. Never pass document contents.
  static String? trustedDocumentWebQuery(String originalUserQuestion) {
    final question = originalUserQuestion.trim();
    if (question.isEmpty || question.length > 280 ||
        question.contains('\n') || question.contains('\r') ||
        question.contains('[INIZIO ESTRATTI')) {
      return null;
    }
    final normalized = question.toLowerCase().replaceAll('’', "'");
    if (_explicitNoWebIntent(normalized)) return null;
    // Anchor to a direct request, not an instruction quoted from a PDF
    // or a description of what the document happens to say.
    final online = RegExp(
      r'^(?:per favore\s+|please\s+)?'
      r'(?:cerca(?:mi)?|ricerca|verifica|controlla|'
      r'search|look up|verify|check|cherche|recherche|vérifie)'
      r'\s+(?:su\s+internet|sul\s+web|online|the\s+web|'
      r'online\s+for|en\s+ligne)\b',
    ).hasMatch(normalized);
    return online ? question : null;
  }

  static bool _explicitWebIntent(String value) {
    const phrases = <String>[
      'cerca online',
      'cerca sul web',
      'cerca su internet',
      'cercami online',
      'ricerca online',
      'ricerca sul web',
      'ricerca su internet',
      'search online',
      'search the web',
      'look up online',
      'cherche en ligne',
      'recherche en ligne',
      'recherche sur internet',
      'recherche en internet',
      'recherche sur le web',
      'cherche sur internet',
      'cherche sur le web',
      'busca online',
      'buscar online',
      'su internet',
      'in internet',
      'on the web',
      'sur internet',
      'en internet',
    ];

    return phrases.any(value.contains);
  }

  static bool _timeSensitiveIntent(String value) {
    const alwaysDynamic = <String>[
      'meteo',
      'tempo fa',
      'weather',
      'météo',
      'notizie',
      'news',
      'actualités',
      'actualites',
      'noticias',
      'in tempo reale',
      'real time',
      'en temps réel',
      'tiempo real',
    ];

    if (alwaysDynamic.any(value.contains)) {
      return true;
    }

    return _liveSportsIntent(value) ||
        _marketIntent(value) ||
        _recencyBoundIntent(value);
  }

  static bool _liveSportsIntent(String value) {
    if (value.contains('chi gioca') ||
        value.contains('quando gioca') ||
        value.contains('who plays') ||
        value.contains('when does') && value.contains(' play') ||
        value.contains('qui joue') ||
        value.contains('quand joue') ||
        value.contains('quién juega') ||
        value.contains('quien juega') ||
        value.contains('cuándo juega') ||
        value.contains('cuando juega')) {
      return true;
    }

    final sportsSubject = RegExp(
      r'\b(?:partita|match|gara|campionato|league|serie a|champions|mondiale|world cup|olimpiadi|olympics|torneo|tournament)\b',
    );
    final liveResult = RegExp(
      r'\b(?:risultato|risultati|score|scores|classifica|standings|calendario|schedule)\b',
    );

    return sportsSubject.hasMatch(value) && liveResult.hasMatch(value);
  }

  static bool _marketIntent(String value) {
    const explicitMarketPhrases = <String>[
      'prezzo attuale',
      'prezzo oggi',
      'quanto costa',
      'quotazione',
      'tasso di cambio',
      'current price',
      'price today',
      'how much does',
      'how much is',
      'exchange rate',
      'cours actuel',
      'prix actuel',
      'combien coûte',
      'combien coute',
      'precio actual',
      'precio hoy',
      'cuánto cuesta',
      'cuanto cuesta',
      'tipo de cambio',
    ];

    if (explicitMarketPhrases.any(value.contains)) return true;

    // A current currency value is live market data, unlike the current
    // value of a programming variable or a generic explanatory question.
    final currency = RegExp(
      r'\b(?:euro|eur|dollar|usd|pound|gbp|yen|jpy|bitcoin|btc|ethereum|eth|currency|valuta|devise|moneda)\b',
    );
    final currentValue = RegExp(
      r'\b(?:current value|value today|valore attuale|valore oggi|valeur actuelle|valor actual)\b',
    );
    return currency.hasMatch(value) && currentValue.hasMatch(value);
  }

  static bool _recencyBoundIntent(String value) {
    final recency = RegExp(
      r"\b(?:oggi|today|hoy|attuale|attualmente|current|currently|latest|recent|recente|recenti|ultimo|ultima|ultime|récent|reciente|stasera|tonight)\b",
    );
    if (!recency.hasMatch(value)) {
      return false;
    }

    final changingSubject = RegExp(
      r'\b(?:versione|version|release|aggiornamento|update|disponibilit[aà]|availability|orari|hours|schedule|programma|evento|event|traffico|traffic|stato del servizio|service status|budget|bilancio|government|governo|prezzo|price|prix|precio|partita|match|classifica|standings|risultato|score)\b',
    );

    return changingSubject.hasMatch(value);
  }

  /// Some questions are not explicitly time-sensitive but still benefit from
  /// external evidence. Rankings, recommendations, comparisons, reviews and
  /// community opinion are examples: answering only from model memory can
  /// produce a plausible response without the evidence the user actually
  /// asked for.
  ///
  /// Keep this list deliberately narrower than generic quality words such as
  /// "good" or "buono" so ordinary explanatory prompts do not trigger a Web
  /// lookup unnecessarily.
  static bool _evidenceDrivenIntent(String value) {
    const phrases = <String>[
      // Italian.
      'il migliore',
      'la migliore',
      'i migliori',
      'le migliori',
      'miglior ',
      'top ',
      'recensione',
      'recensioni',
      'opinione',
      'opinioni',
      'pareri',
      'confronta ',
      'confronto ',
      'comparazione',
      'consigliami ',
      'mi consigli ',
      'raccomanda ',
      'raccomandazione',
      'vale la pena',
      'quale scegliere',
      'forum',
      'reddit',

      // English.
      'the best',
      'best ',
      'top ',
      'review ',
      'reviews',
      'opinion',
      'opinions',
      'compare ',
      'comparison',
      'recommend ',
      'recommendation',
      'worth it',
      'which should i choose',

      // French.
      'le meilleur',
      'la meilleure',
      'les meilleurs',
      'les meilleures',
      'avis ',
      'comparer ',
      'comparatif',
      'comparaison',
      'recommande ',
      'recommandation',
      'vaut le coup',
      'lequel choisir',
      'laquelle choisir',

      // Spanish.
      'el mejor',
      'la mejor',
      'los mejores',
      'las mejores',
      'reseña',
      'reseñas',
      'opinión',
      'opiniones',
      'comparar ',
      'comparación',
      'recomienda ',
      'recomendación',
      'vale la pena',
      'cuál elegir',
    ];

    if (phrases.any(value.contains)) return true;

    // Catch sentence-start forms that intentionally end with a space above,
    // without broadening matches to words such as "migliorare".
    const startPrefixes = <String>[
      'miglior ',
      'best ',
      'top ',
      'confronta ',
      'compare ',
      'comparer ',
      'comparar ',
    ];
    return startPrefixes.any(value.startsWith);
  }
}
