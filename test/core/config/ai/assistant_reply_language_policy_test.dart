import 'package:ai_orchestrator/core/config/ai/assistant_reply_language_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('short greetings and explicit target language produce a hint', () {
    const cases = <String, String>{
      'ciao': 'Italian', ' Ciao! ': 'Italian',
      'bonjour': 'French', 'hello': 'English', 'hola': 'Spanish',
      'parlami in italiano': 'Italian',
      'parlami in inglese': 'English',
      'reply in italian': 'Italian',
      'réponds en espagnol': 'Spanish',
      'responde en francés': 'French',
    };
    for (final entry in cases.entries) {
      expect(AssistantReplyLanguagePolicy.detect(entry.key), entry.value);
      expect(AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: 'Assistant core.', userPrompt: entry.key),
        contains('write in ${entry.value}'));
    }
  });

  test('short named-person Italian facts and corrections keep Italian', () {
    for (final text in [
      'Luca è alto.',
      'Marco è alto.',
      'Jerome è alto.',
      'Non Luca, Nino è alto.',
    ]) {
      expect(AssistantReplyLanguagePolicy.detect(text), 'Italian', reason: text);
      expect(
        AssistantReplyLanguagePolicy.withCurrentTurnHint(
          systemPrompt: 'Assistant core.',
          userPrompt: text,
        ),
        contains('write in Italian'),
        reason: text,
      );
    }
    for (final text in [
      '"Luca è alto."',
      'Luca',
      'Luca is tall.',
      'Luca es alto.',
      'Luca est grand.',
      'Non Luca, Nino è alto. Nino is tall.',
    ]) {
      expect(AssistantReplyLanguagePolicy.detect(text), isNot('Italian'),
          reason: text);
    }
  });

  test('Italian short turns reinforce entire reply, not just fact words', () {
    for (final input in ['Nino è alto.', 'Luca è alto.',
        'Non Luca, Nino è alto.']) {
      final prompt = AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: 'Assistant core.',
        userPrompt: input,
      );
      expect(prompt, contains('write in Italian'), reason: input);
      expect(prompt, contains('Rispondi interamente in italiano'),
          reason: input);
      expect(prompt, contains('Anche le conferme brevi'), reason: input);
      expect(prompt, contains('nomi propri'), reason: input);
    }
    final french = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Assistant core.',
      userPrompt: 'bonjour comment allez-vous',
    );
    expect(french, isNot(contains('Rispondi interamente in italiano')));
    final english = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Assistant core.',
      userPrompt: 'hello',
    );
    expect(english, isNot(contains('Rispondi interamente in italiano')));
    expect(
      AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: 'Assistant core.',
        userPrompt: 'ok',
      ),
      'Assistant core.',
    );
  });

  const quotedCases = <(String, String?)>[
    ('Cosa significa questa frase «what is your name»?', 'Italian'),
    ('Cosa significa questa frase “what is your name”?', 'Italian'),
    ('Cosa significa questa frase "what is your name"?', 'Italian'),
    ('Bonjour, comment dire «what is your name» ?', 'French'),
    ('Can you explain «ciao come posso sapere»?', 'English'),
    ('Puedes decir qué significa «what is your name»?', 'Spanish'),
    ('«what is your name»', null),
    ('“ciao come posso sapere”', null),
    ('"bonjour comment allez-vous"', null),
    ('«reply in english»', null),
    (r'Cosa significa questa frase "he says \"what is your name\""?', 'Italian'),
    (r'"he says \"what is your name\""', null),
    ('Cosa significa questa frase «he says “what is your name”»?', 'Italian'),
    ('what is your name "', 'English'),
    ('Cosa significa questa frase «rispondi in inglese»?', 'Italian'),
    ('rispondi in inglese: «what is your name»', 'English'),
    ('Cosa significa questa frase «what is your name»? Rispondi in inglese', null),
    ('Cosa significa questa frase «what is your name and what can you tell me»? Rispondi in inglese', null),
    ('Can you explain «ciao come posso sapere»? Reply in French!', null),
  ];
  for (final (text, expected) in quotedCases) {
    test('#1104 quoted text is data for language hint: $text', () {
      expect(AssistantReplyLanguagePolicy.detect(text), expected);
      final hinted = AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: 'Original stock.', userPrompt: text);
      if (expected == null) {
        expect(hinted, 'Original stock.');
      } else {
        expect(hinted, contains('write in $expected'));
      }
    });
  }

  test('#1104 unquoted language signals, apostrophes and exact explicit switch remain', () {
    const examples = <(String, String?)>[
      ('rispondi in inglese', 'English'),
      ('ciao sono Giuseppe', 'Italian'),
      ("comment s'appelle mon pote?", 'French'),
      ('what is your name?', 'English'),
      ('come comment', null),
    ];
    for (final (input, expected) in examples) {
      expect(AssistantReplyLanguagePolicy.detect(input), expected, reason: input);
    }
  });

  test('quoted greetings and ambiguous short turns do not select a language', () {
    for (final text in ['"ciao"', 'ciao hello', 'ok', 'italiano']) {
      expect(AssistantReplyLanguagePolicy.detect(text), isNull, reason: text);
    }
  });

  test('follows explicit IT/FR/EN/ES language on each turn', () {
    expect(AssistantReplyLanguagePolicy.detect('ciao sono Giuseppe'), 'Italian');
    expect(AssistantReplyLanguagePolicy.detect('come mi chiamo ?'), 'Italian');
    expect(
      AssistantReplyLanguagePolicy.detect("comment s'appelle mon pote?"),
      'French',
    );
    expect(
      AssistantReplyLanguagePolicy.detect('mon pote est Jérôme'),
      'French',
    );
    expect(
      AssistantReplyLanguagePolicy.detect('what is my name?'),
      'English',
    );
    expect(
      AssistantReplyLanguagePolicy.detect('cómo se llama mi amigo?'),
      'Spanish',
    );
  });

  test('owner French upcoming-episode question overrides Italian history', () {
    const prompt = 'est ce que koyuki hikawa et minato amamya vont finir ensemble dans le prochain episode de la saison 2?';
    expect(AssistantReplyLanguagePolicy.detect(prompt), 'French');
    final system = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Lingua predefinita: italiano.', userPrompt: prompt);
    expect(system, contains('write in French'));
    expect(system, contains('Réponds entièrement en français'));
    expect(AssistantReplyLanguagePolicy.detect('Koyuki Hikawa'), isNull);
  });

  test('declines ambiguous and mixed-language messages', () {
    expect(AssistantReplyLanguagePolicy.detect('ok'), isNull);
    expect(AssistantReplyLanguagePolicy.detect('Giuseppe'), isNull);
    expect(AssistantReplyLanguagePolicy.detect('come comment'), isNull);
    expect(
      AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: 'A custom prompt.',
        userPrompt: 'ok',
      ),
      'A custom prompt.',
    );
  });

  test('language hint is per-turn and does not retain a previous language', () {
    final french = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Assistant core.',
      userPrompt: "comment s'appelle mon pote?",
    );
    final italian = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Assistant core.',
      userPrompt: 'come mi chiamo?',
    );
    expect(french, contains('write in French'));
    expect(italian, contains('write in Italian'));
    expect(italian, isNot(contains('write in French')));
  });
  test('short stadium query stays in Italian without fake dialogue', () {
    const question = 'stadio del real madrid';
    expect(AssistantReplyLanguagePolicy.detect(question), 'Italian');
    final prompt = AssistantReplyLanguagePolicy.withCurrentTurnHint(
      systemPrompt: 'Assistant core.', userPrompt: question,
    );
    expect(prompt, contains('write in Italian'));
    expect(prompt, contains('senza simulare turni'));
    expect(prompt, contains('Non inventare date'));
  });

}
