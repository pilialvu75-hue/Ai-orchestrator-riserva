import 'dart:async';
import 'package:ai_orchestrator/core/runtime/inference/assistant_parallel_answer_verifier.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_query_policy.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:flutter_test/flutter_test.dart';

class _Search extends WebSearchTool {
  final started = Completer<void>();
  final result = Completer<ToolResult>();
  String? sentQuery;
  int calls = 0;

  @override
  Future<ToolResult> executeApprovedQuery({
    required String query,
    required bool Function() isRequestActive,
  }) async {
    calls++;
    sentQuery = query;
    expect(isRequestActive(), isTrue);
    started.complete();
    return result.future;
  }
}

InferenceResponse _answer(String text) =>
    InferenceResponse.finalChunk(text: text, tokensGenerated: 1);

const _source = ToolResult(
  toolId: 'web_search',
  output: 'Example evidence',
  metadata: {'source_pages': [
    {'url': 'https://example.test/planet', 'text': 'Mars has two moons.'},
  ]},
);

void main() {
  test('public question admission is separate from fresh-intent heuristics', () {
    expect(AssistantPublicQueryPolicy.admit('Chi gioca stasera con il PSG?'),
        'Chi gioca stasera con il PSG?');
    expect(AssistantPublicQueryPolicy.admit('What planet has two moons?'),
        'What planet has two moons?');
    for (final prompt in [
      'Qual è il mio indirizzo?', 'What is my password?',
      'Quale telefono 0612345678?', 'What is this email x@y.test?',
      'What is the weather without internet?',
      'Quali notizie?\nPrivate text', 'What is https://example.test/private?',
    ]) {
      expect(AssistantPublicQueryPolicy.admit(prompt), isNull, reason: prompt);
    }
  });

  test('search overlaps generation and only revised answer is published', () async {
    final search = _Search();
    final verifier = AssistantParallelAnswerVerifier(search);
    final generating = Completer<void>();
    final allowDraftFinish = Completer<void>();
    final events = <InferenceResponse>[];
    final previews = <String>[];
    Stream<InferenceResponse> draft() async* {
      expect(search.started.isCompleted, isTrue);
      generating.complete();
      yield InferenceResponse.token(text: 'Venus');
      await allowDraftFinish.future;
      yield _answer('Venus');
    }

    var revised = false;
    final done = verifier.verify(
      draft: draft(), question: 'What planet has two moons?',
      systemPrompt: 'PRIVATE SYSTEM CONTEXT',
      automaticPublicWeb: () => true, isActive: () => true,
      onProvisionalText: previews.add,
      revise: (draft, evidence, original) async* {
        revised = true;
        expect(draft, 'Venus');
        expect(evidence, contains('Mars has two moons'));
        expect(evidence, isNot(contains('PRIVATE SYSTEM CONTEXT')));
        yield _answer('Mars. https://example.test/planet');
      },
    ).forEach(events.add);
    await generating.future;
    expect(search.sentQuery, 'What planet has two moons?');
    search.result.complete(_source);
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
    expect(previews, ['Venus']);
    expect(revised, isFalse);
    allowDraftFinish.complete();
    await done;
    expect(revised, isTrue);
    expect(events.single.text, 'Mars. https://example.test/planet');
    expect(previews, ['Venus']);
  });

  test('independent exact arithmetic corrects wrong draft without Internet', () async {
    final search = _Search();
    final result = await AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('408')), question: '408 × 2',
      systemPrompt: null, automaticPublicWeb: () => false, isActive: () => true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    expect(result.single.text, '816');
    expect(search.calls, 0);
  });

  test('local exact arithmetic never subscribes to the model draft', () async {
    final search = _Search();
    var subscribed = false;
    Stream<InferenceResponse> draft() async* {
      subscribed = true;
      yield InferenceResponse.error('Model unavailable');
    }
    for (final (question, answer) in [
      ('408 × 2', '816'), ('quanto fa 408 / 4?', '102'),
      ('17×23', '391'), ('Quanto fa 17 moltiplicato per 23?', '391'),
      ('what is -7 + 4?', '-3'),
      ('Quanto fa 17 moltiplicato per 24? Rispondi solo con il numero.', '408'),
      ('quanto fa 408 DIVISO PER 4?', '102'),
      ('what is 17 multiplied by 24?', '408'),
      ('combien fait 408 divisé par 4?', '102'),
      ('cuánto es 17 multiplicado por 24?', '408'),
    ]) {
      final result = await AssistantParallelAnswerVerifier(search).verify(
        draft: draft(), question: question, systemPrompt: null,
        automaticPublicWeb: () => true, isActive: () => true,
        directArithmetic: true,
        revise: (_, __, ___) => throw StateError('unexpected revision'),
      ).toList();
      expect(result.single.text, answer);
      expect(result.single.tokensGenerated, 0);
      expect(result.single.terminalState, InferenceTerminalState.success);
    }
    expect(subscribed, isFalse);
    expect(search.calls, 0);
  });

  test('direct arithmetic respects inactive request and leaves unsupported math to model', () async {
    final search = _Search();
    var subscribed = false;
    Stream<InferenceResponse> draft() async* {
      subscribed = true;
      yield _answer('model result');
    }
    final cancelled = await AssistantParallelAnswerVerifier(search).verify(
      draft: draft(), question: '408 × 2', systemPrompt: null,
      automaticPublicWeb: () => false, isActive: () => false,
      directArithmetic: true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    expect(cancelled, isEmpty);
    expect(subscribed, isFalse);
    final unsupported = await AssistantParallelAnswerVerifier(search).verify(
      draft: draft(), question: '3 / 2', systemPrompt: null,
      automaticPublicWeb: () => false, isActive: () => true,
      directArithmetic: true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    expect(unsupported.single.text, 'model result');
    expect(subscribed, isTrue);
    expect(search.calls, 0);
  });

  test('mandatory fresh lookup is not duplicated', () async {
    final search = _Search();
    final result = await AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('ok')), question: 'Quali treni ci sono domani?',
      systemPrompt: null, automaticPublicWeb: () => true, isActive: () => true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    expect(result.single.text, 'ok');
    expect(search.calls, 0);
  });

  test('opt-out and suspected private prompts never dispatch lookup', () async {
    for (final question in ['What planet has two moons?', 'What is my address?']) {
      final search = _Search();
      final result = await AssistantParallelAnswerVerifier(search).verify(
        draft: Stream.value(_answer('ok')), question: question,
        systemPrompt: null,
        automaticPublicWeb: () => question.contains('my'),
        isActive: () => true,
        revise: (_, __, ___) => throw StateError('unexpected revision'),
      ).toList();
      expect(result.single.text, 'ok');
      expect(search.calls, 0);
    }
  });

  test('snippets alone do not count as read evidence', () async {
    final search = _Search();
    search.result.complete(const ToolResult(toolId: 'web_search', output: 'link'));
    final result = await AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('draft')), question: 'What planet has two moons?',
      systemPrompt: null, automaticPublicWeb: () => true, isActive: () => true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    expect(result.first.runtimeNotice, contains('Web verification'));
    expect(result.last.text, 'draft');
  });

  test('revision without any source citation is not accepted as reviewed', () async {
    final search = _Search();
    search.result.complete(_source);
    final result = await AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('draft')), question: 'What planet has two moons?',
      systemPrompt: null, automaticPublicWeb: () => true, isActive: () => true,
      revise: (_, __, ___) => Stream.value(_answer('Mars.')),
    ).toList();
    expect(result.first.runtimeNotice, contains('Web verification'));
    expect(result.last.text, 'draft');
  });

  test('unretrieved revision citation is rejected', () async {
    final search = _Search();
    search.result.complete(_source);
    final result = await AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('draft')), question: 'What planet has two moons?',
      systemPrompt: null, automaticPublicWeb: () => true, isActive: () => true,
      revise: (_, __, ___) => Stream.value(_answer('Mars. https://invented.test/source')),
    ).toList();
    expect(result.first.runtimeNotice, contains('Web verification'));
    expect(result.last.text, 'draft');
  });

  test('revocation while search is in flight prevents revision', () async {
    final search = _Search();
    var allowed = true;
    final done = AssistantParallelAnswerVerifier(search).verify(
      draft: Stream.value(_answer('draft')),
      question: 'What planet has two moons?',
      systemPrompt: null,
      automaticPublicWeb: () => allowed,
      isActive: () => true,
      revise: (_, __, ___) => throw StateError('unexpected revision'),
    ).toList();
    await search.started.future;
    allowed = false;
    search.result.complete(_source);
    final events = await done;
    expect(events.first.runtimeNotice, contains('unavailable'));
    expect(events.last.text, 'draft');
  });

}
