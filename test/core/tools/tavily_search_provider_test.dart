import 'dart:convert';

import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/tools/search/tavily_search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _question = 'Qual è l ultima versione stabile di GitHub CLI?';

void main() {
  test('explicit keyless candidate sends one public basic search, not model answer',
      () async {
    var calls = 0;
    http.Request? captured;
    final client = MockClient((request) async {
      calls++;
      captured = request;
      return http.Response(jsonEncode({
        'answer': 'Invented synthesized answer',
        'results': [
          {'title': 'Official release fixture', 'url': 'https://example.test/latest',
           'content': 'Fixture snippet', 'raw_content': 'Not opened by AIO'},
          {'title': 'Duplicate', 'url': 'https://example.test/latest', 'content': 'dup'},
          {'title': 'Query URL', 'url': 'https://example.test/?token=synthetic', 'content': 'not opened'},
          {'title': 'Invalid', 'url': 'file:///etc/passwd', 'content': 'not opened'},
        ],
      }), 200);
    });
    final provider = TavilySearchProvider(
      client: client, mode: TavilySearchMode.keyless,
      isSelectedAndAuthorized: () => true,
    );
    final tool = WebSearchTool(searchProvider: provider);
    final result = await tool.execute({'query': _question});
    expect(calls, 1);
    final request = captured!;
    // WebSearchTool asks the provider for the shared bounded discovery pool
    // (8) even when it renders only the default five, to preserve its cache
    // and source-reading behavior. Assert outside MockClient so a fixture
    // assertion cannot be reported as a transport failure.
    expect(request.url.toString(), 'https://api.tavily.com/search');
    expect(request.method, 'POST');
    expect(request.followRedirects, isFalse);
    expect(request.headers['x-tavily-access-mode'], 'keyless');
    expect(request.headers.containsKey('authorization'), isFalse);
    expect(jsonDecode(request.body), {
      'query': _question,
      'search_depth': 'basic',
      'max_results': searchResultsLimit,
      'topic': 'general',
      'auto_parameters': false,
      'include_answer': false,
      'include_raw_content': false,
      'include_images': false,
      'include_usage': true,
    });
    expect(result.success, isTrue, reason: result.error);
    final results = result.metadata['results'] as List;
    expect(results, hasLength(1));
    expect(result.output, contains('Fixture snippet'));
    expect(result.output, isNot(contains('Invented synthesized answer')));
    expect(result.output, isNot(contains('Not opened by AIO')));
    expect(result.output, isNot(contains('synthetic')));
  });

  test('explicit keyed mode sends only a verified free key, not keyless header', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(request.headers['authorization'], 'Bearer fixture-key');
      expect(request.headers.containsKey('x-tavily-access-mode'), isFalse);
      return http.Response('{"results":[]}', 200);
    });
    final provider = TavilySearchProvider(
      client: client, mode: TavilySearchMode.keyed,
      isSelectedAndAuthorized: () => true,
      secureKey: () => 'fixture-key',
      keyedFreeOnlyConfirmed: () => true,
    );
    expect(await provider.search(_question), isEmpty);
    expect(calls, 1);
  });

  test('unselected, private, missing or unverified free account makes zero calls',
      () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw AssertionError('No external request allowed');
    });
    final providers = [
      TavilySearchProvider(client: client, mode: TavilySearchMode.keyless,
        isSelectedAndAuthorized: () => false),
      TavilySearchProvider(client: client, mode: TavilySearchMode.keyed,
        isSelectedAndAuthorized: () => true, secureKey: () => 'fixture-key',
        keyedFreeOnlyConfirmed: () => false),
      TavilySearchProvider(client: client, mode: TavilySearchMode.keyed,
        isSelectedAndAuthorized: () => true, secureKey: () => null,
        keyedFreeOnlyConfirmed: () => true),
    ];
    for (final provider in providers) {
      await expectLater(provider.search(_question),
        throwsA(isA<SearchDiscoveryUnavailable>()));
    }
    final publicOnly = TavilySearchProvider(
      client: client, mode: TavilySearchMode.keyless,
      isSelectedAndAuthorized: () => true,
    );
    await expectLater(publicOnly.search('Qual è il mio token segreto?'),
        throwsA(isA<SearchDiscoveryUnavailable>()));
    expect(calls, 0);
  });

  test('rate limit and free-plan cap stop instance without retries or access-mode switch',
      () async {
    for (final (status, reason) in [
      (429, SearchDiscoveryUnavailableReason.rateLimited),
      (432, SearchDiscoveryUnavailableReason.quotaExhausted),
      (433, SearchDiscoveryUnavailableReason.quotaExhausted),
    ]) {
      var calls = 0;
      final provider = TavilySearchProvider(
        client: MockClient((request) async {
          calls++;
          expect(request.headers['x-tavily-access-mode'], 'keyless');
          return http.Response('Untrusted upgrade prompt', status);
        }),
        mode: TavilySearchMode.keyless, isSelectedAndAuthorized: () => true,
      );
      final tool = WebSearchTool(searchProvider: provider,
        includeErrorDetailsInDiagnostics: false);
      for (var i = 0; i < 2; i++) {
        final result = await tool.execute({'query': _question});
        expect(result.success, isFalse);
        expect(result.output, isEmpty);
        expect(result.metadata['failure_reason'], reason.code);
        expect(result.error, isNot(contains('upgrade prompt')));
      }
      expect(calls, 1);
    }
  });
}
