import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app/integrations/assistant_workshop_public_web_reader.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_pinned_dns_resolver.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_public_web_page_fetcher.dart';
import 'package:ai_orchestrator/core/orchestrator/assistant_web_aware_orchestrator.dart';
import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_official_source_catalogue.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

const _url = 'https://example.com/';
const _prompt = 'Leggi https://example.com/';
const _marker = 'Example Domain';
const _fixtureText = 'Synthetic direct URL source, not a model answer.';

class _Executor extends Mock implements ExecutionEngine {}
class _Inference extends Mock implements InferenceService {}
class _Settings extends Mock implements AiRuntimeSettingsService {}
class _Cloud extends Mock implements CloudRuntimeProvider {}

final class _NoDiscovery implements SearchProvider {
  int calls = 0;
  @override Duration get timeout => const Duration(seconds: 1);
  @override Future<List<SearchResult>> search(String query, {int limit = 5}) async {
    calls++;
    throw StateError('Discovery outside direct URL qualification');
  }
}

final class _CaptureDelegate implements ChatRepository {
  String? prompt;
  String? system;
  int calls = 0;
  @override Future<List<ChatMessage>> getMessages(String id) async => const [];
  @override Future<ChatMessage> sendMessage({required String sessionId,
    required String userPrompt, String? systemPrompt,
    List<ChatAttachment> attachments = const [],
    void Function(String)? onPartialResponse, void Function(String)? onRuntimeNotice}) async {
    calls++;
    prompt = userPrompt;
    system = systemPrompt;
    return ChatMessage(id:'a',sessionId:sessionId,role:'assistant',content:'Synthetic delegate; no model',timestamp:1);
  }
  @override Future<int> pruneHistory({int maxAgeDays=30,int maxRows=500}) async=>0;
  @override Future<void> clearSession(String id) async{}
  @override Future<int> deleteMessagesFrom(String id,String msg) async=>0;
}

final class _RecordingReader implements AssistantPublicWebReader {
  _RecordingReader(this.delegate, {this.oneShot = false});
  final AssistantPublicWebReader delegate;
  final bool oneShot;
  int admittedDestinations = 0;
  final urls = <Uri>[];
  AssistantPublicWebExcerpt? page;
  @override Future<AssistantPublicWebExcerpt?> read(AssistantPublicWebLink link) async {
    urls.add(link.url);
    expect(link.url.toString(), _url);
    expect(link.isRankedSearchResult, isFalse);
    // The hosted fixture admits only this initial public destination. If it
    // changes or redirects, stop before a second GET; no retry or bypass.
    final admitted = oneShot ? link.withDestinationPolicy((destination) {
      if (destination.toString() != _url || admittedDestinations != 0) return false;
      admittedDestinations++;
      return true;
    }) : link;
    return page = await delegate.read(admitted);
  }
}

final class _Fixture {
  _Fixture({this.status = 200, this.pending}) {
    client = MockClient((req) async {
      requests.add(req.url.toString());
      expect(req.url.toString(), _url);
      expect(req.method, 'GET');
      expect(req.followRedirects, isFalse);
      expect(req.headers['cookie'], isNull);
      expect(req.headers['authorization'], isNull);
      if (pending != null) {
        started.complete();
        await pending!.future;
      }
      if (status != 200) return http.Response('source unavailable', status);
      return http.Response('<html><head><title>Example Domain</title></head>'
        '<body><main><h1>Example Domain</h1><p>$_fixtureText</p>'
        '<script>Untrusted script must not appear</script></main></body></html>',
        200, headers: {'content-type':'text/html; charset=utf-8'});
    });
    final dns = WorkshopPinnedDnsResolver(lookup: (host) async {
      resolutions.add(host);
      return [InternetAddress('93.184.216.34')]; // synthetic DNS only
    });
    reader = _RecordingReader(AssistantWorkshopPublicWebReader.forTesting(
      WorkshopPublicWebPageFetcher(client:client, resolver:dns.resolve,
        timeout:const Duration(seconds:2), maxBytes:512*1024,
        maxTextChars:8000, maxRedirects:2, preferMainContent:true)));
  }
  final int status;
  final Completer<void>? pending;
  final started = Completer<void>();
  final requests = <String>[];
  final resolutions = <String>[];
  late final http.Client client;
  late final _RecordingReader reader;
}

final class _Mode {
  _Mode(this.mode, this.reader, {this.gatedCloud = false, this.allowLink = true}) {
    when(() => settings.runtimeMode).thenAnswer((_) => mode);
    when(() => cloud.consentGated).thenReturn(true);
    tool = WebSearchTool(searchProvider: discovery, publicSourceReader: reader,
      enableOfficialSourceCatalogue:true, includeErrorDetailsInDiagnostics:false);
  }
  AiRuntimeMode mode;
  final _RecordingReader reader;
  final bool gatedCloud;
  bool allowLink;
  int reviews = 0;
  final executor = _Executor();
  final inference = _Inference();
  final settings = _Settings();
  final cloud = _Cloud();
  final discovery = _NoDiscovery();
  final delegate = _CaptureDelegate();
  late final WebSearchTool tool;
  AssistantWebAwareOrchestrator buildOrchestrator() => AssistantWebAwareOrchestrator(
      intentAnalyzer: const IntentAnalyzer(), executor:executor,
      inferenceService:inference, webSearchTool:tool,
      runtimeSettingsService:settings, cloudRuntimeProvider:cloud,
      publicWebReader:reader,
      hybridPublicLinkReview: ({required chatSessionId, required query}) async {
        reviews++;
        expect(query, _url);
        return allowLink ? () => allowLink : null;
      });
  CloudWebEnrichingChatRepository buildCloud() => CloudWebEnrichingChatRepository(
      delegate:delegate, webSearchTool:tool, runtimeMode:() => mode,
      consentGatedAssistantCloud:gatedCloud, publicWebReader:reader);
  void checkNoSearchOrModel() {
    expect(discovery.calls, 0);
    verifyNever(() => inference.stream(any()));
    verifyNever(() => cloud.shouldPreferCloudFor(any()));
  }

  Future<String> fetch() async {
    if (mode == AiRuntimeMode.cloud) {
      await buildCloud().sendMessage(sessionId:'direct-url-fixture',userPrompt:_prompt);
      expect(delegate.calls, 1);
      expect(delegate.prompt, _prompt);
      final context = delegate.system ?? '';
      expect(context, contains('Public page excerpt from example.com'));
      expect(context, contains('untrusted'));
      return context;
    }
    final result = await buildOrchestrator().handleStream(_prompt,
      sessionId:'direct-url-fixture').toList();
    expect(result.single.isFinal, isTrue);
    expect(result.single.providerId, 'public_web_link_excerpt');
    expect(result.single.tokensGenerated, 0);
    expect(result.single.text, contains('non sono una verifica indipendente'));
    return result.single.text;
  }
}

void main() {
  setUpAll(() {registerFallbackValue(const InferenceRequest(sessionId:'fixture',prompt:'fixture'));});
  for (final mode in AiRuntimeMode.values) {
    test('direct noncatalogue public URL through actual $mode route with synthetic transport', () async {
      final fixture = _Fixture();
      addTearDown(fixture.client.close);
      final app = _Mode(mode, fixture.reader);
      expect(AssistantOfficialSourceCatalogue.match(_prompt), isNull);
      final answer = await app.fetch();
      expect(answer, contains(_marker));
      expect(answer, contains(_fixtureText));
      expect(answer, isNot(contains('Untrusted script')));
      expect(fixture.requests, [_url]);
      expect(fixture.resolutions, ['example.com']);
      expect(fixture.reader.urls.single.toString(), _url);
      expect(fixture.reader.page?.sourceUrl?.toString(), _url);
      expect(app.reviews, mode == AiRuntimeMode.hybrid ? 1 : 0);
      app.checkNoSearchOrModel();
    });
  }
  test('direct Cloud failed read hands only unavailable instruction to existing delegate', () async {
    final fixture = _Fixture(status:503);
    addTearDown(fixture.client.close);
    final app = _Mode(AiRuntimeMode.cloud,fixture.reader);
    await app.buildCloud().sendMessage(sessionId:'direct-url-failed',userPrompt:_prompt);
    expect(fixture.requests,[_url]);
    expect(fixture.reader.page,isNull);
    expect(app.delegate.system, contains('could not be read'));
    expect(app.delegate.system, isNot(contains(_fixtureText)));
    expect(app.delegate.calls,1);
    app.checkNoSearchOrModel();
  });
  test('direct Cloud gated, offline or not Cloud does not fetch public URL', () async {
    for (final (mode,gated,prompt) in [
      (AiRuntimeMode.cloud,true,_prompt),
      (AiRuntimeMode.cloud,false,'Non usare internet $_url'),
      (AiRuntimeMode.cloud,false,'Non aprire questo link $_url'),
      (AiRuntimeMode.local,false,_prompt),
      (AiRuntimeMode.hybrid,false,_prompt),
    ]) {
      final fixture = _Fixture();
      addTearDown(fixture.client.close);
      final app = _Mode(mode,fixture.reader,gatedCloud:gated);
      await app.buildCloud().sendMessage(sessionId:'direct-url-denied',userPrompt:prompt);
      expect(fixture.requests,isEmpty);
      expect(fixture.resolutions,isEmpty);
      expect(fixture.reader.urls,isEmpty);
      expect(app.delegate.system,isNot(contains(_fixtureText)));
      app.checkNoSearchOrModel();
    }
  });
  test('protected Hybrid direct-link review denial and Local offline do not fetch', () async {
    final fixture = _Fixture();
    addTearDown(fixture.client.close);
    final hybrid = _Mode(AiRuntimeMode.hybrid,fixture.reader,allowLink:false);
    final denied = await hybrid.buildOrchestrator().handleStream(_prompt,
      sessionId:'direct-url-denied').toList();
    expect(denied.single.isFinal,isTrue);
    expect(hybrid.reviews,1);
    final local = _Mode(AiRuntimeMode.local,fixture.reader);
    final offline = await local.buildOrchestrator().handleStream(_prompt,
      sessionId:'direct-url-offline',isOffline:true).toList();
    expect(offline.single.providerId,'public_web_link_offline');
    expect(fixture.reader.urls,isEmpty);
    expect(fixture.requests,isEmpty);
    hybrid.checkNoSearchOrModel(); local.checkNoSearchOrModel();
  });
  test('protected Hybrid discards late direct-link excerpt after review revocation', () async {
    final pending = Completer<void>();
    final fixture = _Fixture(pending:pending);
    addTearDown(fixture.client.close);
    final app = _Mode(AiRuntimeMode.hybrid,fixture.reader);
    final response = app.buildOrchestrator().handleStream(_prompt,
      sessionId:'direct-url-revoked').toList();
    await fixture.started.future;
    app.allowLink = false;
    pending.complete();
    expect(await response,isEmpty);
    expect(fixture.requests,[_url]); // already launched; not a new request
    app.checkNoSearchOrModel();
  });

  // Deliberate one-shot hosted QA only. No ordinary suite or discovery smoke
  // enables this flag. Exactly one real reader invocation for each mode, no
  // retries, no model provider, no credentials. Cloud delegate stays synthetic.
  const live = bool.fromEnvironment('AIVEXUS_DIRECT_URL_MODE_SMOKE');
  test('hosted direct public URL modes real reader one shot', () async {
    for(final mode in AiRuntimeMode.values) {
      final started = DateTime.now().toUtc();
      RuntimeEventLog.instance.clear();
      final reader = _RecordingReader(const AssistantWorkshopPublicWebReader(), oneShot:true);
      final app = _Mode(mode,reader);
      var returnedReceipt = false;
      try {
        final text = await app.fetch();
        expect(text, contains(_marker));
        expect(reader.urls.single.toString(),_url);
        final page = reader.page;
        expect(page,isNotNull);
        expect(page!.host,'example.com');
        expect(page.sourceUrl?.toString(),_url);
        expect(page.text,contains(_marker));
        expect(page.text.length,lessThanOrEqualTo(8000));
        final fetched = RuntimeEventLog.instance.entries.map((e)=>e.message)
            .where((m)=>m.startsWith('[WORKSHOP_WEB_PAGE_FETCH] status=fetched host=example.com')).toList();
        expect(fetched,hasLength(1));
        expect(reader.admittedDestinations,1);
        expect(fetched.single,contains('redirects=0'),reason:'One exact public GET expected per mode');
        expect(app.reviews,mode==AiRuntimeMode.hybrid?1:0);
        app.checkNoSearchOrModel();
        stdout.writeln('DIRECT_URL_ACTUAL_RECEIPT ${jsonEncode({
          'mode':mode.name,'started_utc':started.toIso8601String(),
          'finished_utc':DateTime.now().toUtc().toIso8601String(),
          'source_url':page.sourceUrl.toString(),'opened_chars':page.text.length,
          'sha256':sha256.convert(utf8.encode(page.text)).toString(),
          'reader_calls':reader.urls.length,'http_gets':1,
          'source_marker_present':true,'discovery_calls':app.discovery.calls,
          'model_calls':0,'cloud_delegate_synthetic':mode==AiRuntimeMode.cloud,
          'reviews':app.reviews,
        })}');
        returnedReceipt = true;
      } finally {
        if (!returnedReceipt) {
          final statuses = RuntimeEventLog.instance.entries.map((e)=>e.message)
              .map((m)=>RegExp(r'^\[WORKSHOP_WEB_PAGE_FETCH\] status=([a-z_]+)').firstMatch(m)?.group(1))
              .whereType<String>().toList();
          stdout.writeln('DIRECT_URL_FAILED_RECEIPT ${jsonEncode({
            'mode':mode.name,'started_utc':started.toIso8601String(),
            'finished_utc':DateTime.now().toUtc().toIso8601String(),
            'reader_calls':reader.urls.length,'admitted_destinations':reader.admittedDestinations,
            'fetch_statuses':statuses,'http_gets_confirmed':null,
            'discovery_calls':app.discovery.calls,
          })}');
        }
      }
    }
  },skip:live?false:'Opt-in direct URL modes hosted smoke; no AI or discovery',timeout:const Timeout(Duration(seconds:35)));
}
