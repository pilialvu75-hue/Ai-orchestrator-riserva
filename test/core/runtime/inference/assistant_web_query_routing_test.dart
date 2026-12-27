import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:ai_orchestrator/core/orchestrator/assistant_web_aware_orchestrator.dart';
import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_query_policy.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';

class _Executor extends Mock implements ExecutionEngine {}
class _Inference extends Mock implements InferenceService {}
class _Search extends Mock implements WebSearchTool {}
class _Settings extends Mock implements AiRuntimeSettingsService {}
class _Cloud extends Mock implements CloudRuntimeProvider {}

const _topic = 'atlante sintetico';
const _fixture = ToolResult(
  toolId: 'web_search',
  output: 'Synthetic fixture only: https://example.test/atlas',
  metadata: {'source_pages': [
    {'url': 'https://example.test/atlas', 'text': 'Synthetic opened page.'},
  ]},
);

void main() {
  setUpAll(() {
    registerFallbackValue(() => true);
    registerFallbackValue(const InferenceRequest(sessionId: 'fixture', prompt: 'fixture'));
  });

  late _Inference inference;
  late _Search search;
  late _Settings settings;
  late _Cloud cloud;

  setUp(() {
    inference = _Inference();
    search = _Search();
    settings = _Settings();
    cloud = _Cloud();
    when(() => search.id).thenReturn('web_search');
    when(() => search.execute(any())).thenAnswer((_) async => _fixture);
    when(() => search.executeApprovedQuery(
      query: any(named: 'query'), isRequestActive: any(named: 'isRequestActive'),
    )).thenAnswer((_) async => _fixture);
    when(() => cloud.consentGated).thenReturn(false);
    when(() => cloud.shouldPreferCloudFor(any())).thenReturn(false);
    when(() => inference.stream(any())).thenAnswer(
      (_) => Stream.value(InferenceResponse.finalChunk(text: 'fixture answer', tokensGenerated: 1)),
    );
  });

  AssistantWebAwareOrchestrator build({HybridWebQueryReview? review}) =>
      AssistantWebAwareOrchestrator(
        intentAnalyzer: const IntentAnalyzer(), executor: _Executor(),
        inferenceService: inference, webSearchTool: search,
        runtimeSettingsService: settings, cloudRuntimeProvider: cloud,
        hybridWebQueryReview: review,
      );

  test('canonical extraction removes complete command before generic prefixes', () {
    for (final prompt in [
      'Cerca su internet $_topic',
      'Cerca in internet $_topic',
      'Cerca sul web $_topic',
      'Cercami su internet $_topic',
      'Cercami in internet $_topic',
      'Cercami sul web $_topic',
      'Ricerca in internet $_topic',
      'Search online $_topic',
      'Search online for $_topic',
      'Search the web for $_topic',
      'Look up on the internet $_topic',
      'Recherche sur internet $_topic',
      'Busca en internet $_topic',
      'Buscar en internet $_topic',
    ]) {
      expect(AssistantWebSearchPolicy.isExplicitSearchCommand(prompt), isTrue);
      expect(AssistantWebSearchPolicy.extractQuery(prompt), _topic, reason: prompt);
    }
  });

  // Preserve old contextual command and generic topic behavior.
  test('bare commands and ordinary prompts are not rewritten to empty', () {
    expect(AssistantWebSearchPolicy.isContextualWebRequest('Cerca in internet'), isTrue);
    expect(AssistantWebSearchPolicy.extractQuery('Cerca in internet'), isNotEmpty);
    expect(AssistantWebSearchPolicy.extractQuery('atlante sintetico'), _topic);
    expect(AssistantWebSearchPolicy.extractQuery('Search for $_topic'), _topic);
  });

  for (final mode in [AiRuntimeMode.local, AiRuntimeMode.hybrid]) {
    test('$mode explicit search sends canonical synthetic topic', () async {
      when(() => settings.runtimeMode).thenReturn(mode);
      final input = 'Cerca su internet $_topic';
      await build().handleStream(input, sessionId: 'query-fixture').drain<void>();
      final params = verify(() => search.execute(captureAny())).captured.single as Map<String, dynamic>;
      expect(params['query'], _topic);
      final request = verify(() => inference.stream(captureAny())).captured.single as InferenceRequest;
      expect(request.prompt, input);
      expect(request.systemPrompt, contains('https://example.test/atlas'));
    });
  }

  test('base legacy news and find commands keep their topic', () async {
    when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.local);
    await build().handleStream('Notizie su $_topic', sessionId: 'news-fixture').drain<void>();
    await build().handleStream('Find $_topic', sessionId: 'find-fixture').drain<void>();
    final params = verify(() => search.execute(captureAny())).captured;
    expect(params.map((v) => (v as Map<String, dynamic>)['query']), [_topic, _topic]);
  });

  test('protected Hybrid keeps legacy reviewed query and automatic admission boundary', () async {
    when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.hybrid);
    when(() => cloud.consentGated).thenReturn(true);
    const factualTopic = 'chi ha inventato il telescopio';
    const legacy = 'su internet $factualTopic';
    String? reviewed;
    await build(review: ({required String chatSessionId, required String query}) async {
      reviewed = query;
      // Preserve the bootstrap's existing automatic-public eligibility:
      // this query still needs its separate explicit Web review.
      expect(AssistantPublicQueryPolicy.admit(query), isNot(query));
      return () => true;
    }).handleStream('Cercami su internet $factualTopic', sessionId: 'protected-fixture').drain<void>();
    expect(reviewed, legacy);
    verify(() => search.executeApprovedQuery(query: legacy,
      isRequestActive: any(named: 'isRequestActive'))).called(1);
    verifyNever(() => search.execute(any()));
    final request = verify(() => inference.stream(captureAny())).captured.single as InferenceRequest;
    expect(request.allowWebSearchTool, isFalse);
    expect(request.routeDirective, InferenceRouteDirective.localOnly);
  });

  test('Cloud rejects mixed command whitespace at original admission boundary', () async {
    const invalid = [
      'Cerca\nsu internet atlante sintetico',
      'Cerca su internet\natlante sintetico',
      'Cerca\r\nsu internet atlante sintetico',
      'Cerca su internet\r\natlante sintetico',
      'Cerca\tsu internet atlante sintetico',
      'Cerca su internet\tatlante sintetico',
      'Cerca\u00a0su internet atlante sintetico',
      'Cerca su internet\u00a0atlante sintetico',
      'Cercami su internet \tatlante sintetico',
      'Search online for\natlante sintetico',
    ];
    final tool = _Tool();
    final repository = CloudWebEnrichingChatRepository(
      delegate: _ChatRepository(), webSearchTool: tool, runtimeMode: () => AiRuntimeMode.cloud,
    );
    for (final prompt in invalid) {
      expect(AssistantPublicQueryPolicy.admit(prompt, allowTopicFragment: true), isNull, reason: prompt);
      await repository.sendMessage(sessionId: 'mixed-whitespace', userPrompt: prompt);
    }
    expect(tool.queries, isEmpty);
  });

  test('Cloud canonicalization cannot widen prior length admission', () async {
    final tool = _Tool();
    final repository = CloudWebEnrichingChatRepository(
      delegate: _ChatRepository(), webSearchTool: tool, runtimeMode: () => AiRuntimeMode.cloud,
    );
    for (final n in [195, 190]) {
      final prompt = 'Cercami su internet ${'a' * n}';
      expect(AssistantPublicQueryPolicy.admit(prompt, allowTopicFragment: true), isNull);
      await repository.sendMessage(sessionId: 'length-denied', userPrompt: prompt);
    }
    expect(tool.queries, isEmpty);
    final accepted = 'a' * 187;
    await repository.sendMessage(sessionId: 'length-admitted', userPrompt: 'Cercami su internet $accepted');
    expect(tool.queries, [accepted]);
  });

  test('Cloud decorator sends canonical query only via existing admission', () async {
    final delegate = _ChatRepository();
    final tool = _Tool();
    final repository = CloudWebEnrichingChatRepository(
      delegate: delegate, webSearchTool: tool, runtimeMode: () => AiRuntimeMode.cloud,
    );
    await repository.sendMessage(sessionId: 'cloud-fixture', userPrompt: 'Search online $_topic');
    expect(tool.queries, [_topic]);
    expect(delegate.systemPrompt, contains('https://example.test/atlas'));
    expect(AssistantPublicQueryPolicy.admit('Search online my private code',
      allowTopicFragment: true), isNull);
  });
}

final class _Tool implements Tool {
  final queries = <String>[];
  @override String get id => 'web_search';
  @override String get name => 'Fixture';
  @override String get description => 'Synthetic fixture';
  @override Future<ToolResult> execute(Map<String, dynamic> parameters) async {
    queries.add(parameters['query'] as String);
    return _fixture;
  }
}

final class _ChatRepository extends Mock implements ChatRepository {
  String? systemPrompt;
  @override
  Future<ChatMessage> sendMessage({
    required String sessionId, required String userPrompt, String? systemPrompt,
    List<ChatAttachment> attachments = const [], void Function(String)? onPartialResponse,
    void Function(String)? onRuntimeNotice,
  }) async {
    this.systemPrompt = systemPrompt;
    return ChatMessage(id: 'assistant', sessionId: sessionId, role: 'assistant',
      content: 'fixture answer', timestamp: 0);
  }
}
