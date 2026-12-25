import 'dart:io';

import 'package:ai_orchestrator/app/integrations/assistant_workshop_public_web_reader.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_public_web_page_fetcher.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_source_fallback.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_lite_provider.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_provider.dart';
import 'package:ai_orchestrator/core/tools/search/expiring_search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/fallback_search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _latestUrl = 'https://github.com/cli/cli/releases/latest';
const _query = 'GitHub CLI latest stable release site:github.com/cli/cli/releases';

List<Map<String, dynamic>> _openedPages(Map<String, Object?> metadata) =>
    (metadata['source_pages'] as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();

http.Response _discoveryResponse() => http.Response(
      '<html><body><table>'
      '<tr><td><a class="result-link" href="//duckduckgo.com/l/?uddg='
      'https%3A%2F%2Fgithub.com%2Fcli%2Fcli%2Freleases%2Flatest">'
      'Latest GitHub CLI release</a></td></tr>'
      '<tr><td class="result-snippet">Untrusted old snippet: 1.0.0</td></tr>'
      '</table></body></html>',
      200,
      headers: {'content-type': 'text/html'},
    );

void main() {
  test('real discovery parser opens release, follows redirect and keeps actual evidence fresh',
      () async {
    var searchRequests = 0;
    var pageRequests = 0;
    var fixtureVersion = '9.87.6';
    final requests = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url.toString());
      if (request.url.host == 'lite.duckduckgo.com') {
        searchRequests++;
        expect(request.method, 'POST');
        expect(request.bodyFields['q'], _query);
        return _discoveryResponse();
      }
      pageRequests++;
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.url.host, 'github.com');
      if (request.url.toString() == _latestUrl) {
        return http.Response('', 302, headers: {
          'location': '/cli/cli/releases/tag/v$fixtureVersion',
        });
      }
      expect(request.url.path, '/cli/cli/releases/tag/v$fixtureVersion');
      final boilerplate = List.filled(900, 'Navigation boilerplate').join(' ');
      return http.Response(
        '<html><head><title>Generated release fixture</title></head>'
        '<body><header>$boilerplate</header>'
        '<main><h1>GitHub CLI $fixtureVersion</h1>'
        '<p>Latest stable release fixture.</p>'
        '<script>Invented script text 0.0.0</script></main></body></html>',
        200, headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    final fetcher = WorkshopPublicWebPageFetcher(
      client: client,
      resolver: (_) async => [InternetAddress('93.184.216.34')],
      maxBytes: 512 * 1024,
      maxTextChars: 8000,
      maxRedirects: 2,
      preferMainContent: true,
    );
    final reader = AssistantWorkshopPublicWebReader.forTesting(fetcher);
    final tool = WebSearchTool(
      searchProvider: DuckDuckGoLiteProvider(client: client),
      searchCache: ExpiringSearchCache(),
      publicSourceReader: reader,
    );

    Future<void> checkCurrentSource() async {
      final result = await tool.executeApprovedQuery(
        query: _query, isRequestActive: () => true,
      );
      expect(result.success, isTrue);
      expect(result.metadata['source_pages_read'], 1);
      expect(AssistantWebSourceFallback.hasOpenedPublicSource(result), isTrue);
      final source = _openedPages(result.metadata).single;
      final actual = 'https://github.com/cli/cli/releases/tag/v$fixtureVersion';
      expect(source['url'], actual);
      expect(source['requested_url'], _latestUrl);
      expect(source['text'], contains('GitHub CLI $fixtureVersion'));
      expect(source['text'], contains('Latest stable release fixture'));
      expect(source['text'], isNot(contains('Navigation boilerplate')));
      expect(source['text'], isNot(contains('Invented script text')));
      expect(source['text'], isNot(contains('1.0.0')));
      // Discovery remains visible as a separate, untrusted snippet.
      expect(result.output, contains('Source URL: $actual'));
      expect(result.output, contains('Snippet: Untrusted old snippet: 1.0.0'));
    }

    await checkCurrentSource();
    // Discovery may be cached; a selected source must be reopened for the new
    // release, not represented by the older snippet or previous real excerpt.
    fixtureVersion = '9.87.7';
    await checkCurrentSource();
    expect(searchRequests, 1);
    expect(pageRequests, 4);
    expect(requests, contains('https://github.com/cli/cli/releases/tag/v9.87.6'));
    expect(requests.last, 'https://github.com/cli/cli/releases/tag/v9.87.7');
    client.close();
  });

  test('search discovery does not count a failed or query-bearing redirected source',
      () async {
    for (final queryRedirect in [false, true]) {
      final pageRequests = <String>[];
      final resolvedHosts = <String>[];
      final client = MockClient((request) async {
        if (request.url.host == 'lite.duckduckgo.com') {
          return _discoveryResponse();
        }
        pageRequests.add(request.url.toString());
        if (!queryRedirect) {
          return http.Response('Unopened page', 503);
        }
        if (request.url.toString() == _latestUrl) {
          return http.Response('', 302, headers: {
            'location': '/cli/cli/releases/tag/v9.87.6?token=synthetic-only',
          });
        }
        return http.Response('<main>Private redirect URL fixture</main>', 200,
          headers: {'content-type': 'text/html'});
      });
      final tool = WebSearchTool(
        searchProvider: DuckDuckGoLiteProvider(client: client),
        publicSourceReader: AssistantWorkshopPublicWebReader.forTesting(
          WorkshopPublicWebPageFetcher(
            client: client,
            resolver: (host) async {
              resolvedHosts.add(host);
              return [InternetAddress('93.184.216.34')];
            },
            preferMainContent: true,
          ),
        ),
      );
      final result = await tool.executeApprovedQuery(
        query: _query, isRequestActive: () => true,
      );
      expect(result.success, isTrue, reason: 'Discovery itself succeeded');
      expect(result.metadata['source_pages_read'], 0);
      expect(_openedPages(result.metadata), isEmpty);
      expect(result.output, isNot(contains('synthetic-only')));
      expect(result.output, isNot(contains('Private redirect URL fixture')));
      expect(result.output, contains('Untrusted old snippet'));
      // Reject before the second DNS lookup or outbound GET, not merely before
      // citation construction. The old implementation fetched queryRedirect.
      expect(pageRequests, [_latestUrl]);
      expect(resolvedHosts, ['github.com']);
      client.close();
    }
  });

  test('ranked redirects to unapproved destinations cause no DNS or HTTP',
      () async {
    for (final destination in [
      'https://other.example.com/public?tracking=synthetic-only',
      'https://other.example.com/public?',
      'https://user:pass@other.example.com/public',
      'https://other.example.com:8443/public',
      'https://youtube.com/watch?v=fixture',
      'http://other.example.com/public',
    ]) {
      final pageRequests = <String>[];
      final resolvedHosts = <String>[];
      final client = MockClient((request) async {
        if (request.url.host == 'lite.duckduckgo.com') {
          return _discoveryResponse();
        }
        pageRequests.add(request.url.toString());
        if (request.url.toString() == _latestUrl) {
          return http.Response('', 302, headers: {'location': destination});
        }
        fail('The real reader requested an unapproved redirect destination.');
      });
      try {
        final tool = WebSearchTool(
          searchProvider: DuckDuckGoLiteProvider(client: client),
          publicSourceReader: AssistantWorkshopPublicWebReader.forTesting(
            WorkshopPublicWebPageFetcher(
              client: client,
              resolver: (host) async {
                resolvedHosts.add(host);
                return [InternetAddress('93.184.216.34')];
              },
              preferMainContent: true,
            ),
          ),
        );
        final result = await tool.executeApprovedQuery(
          query: _query, isRequestActive: () => true,
        );
        expect(result.success, isTrue, reason: 'Ranked discovery still succeeded');
        expect(result.metadata['source_pages_read'], 0);
        expect(_openedPages(result.metadata), isEmpty);
        expect(pageRequests, [_latestUrl], reason: destination);
        expect(resolvedHosts, ['github.com'], reason: destination);
        expect(result.output, isNot(contains('synthetic-only')));
      } finally {
        client.close();
      }
    }
  });

  test('ranked request revoked during DNS never sends the page GET', () async {
    var active = true;
    final pageRequests = <String>[];
    final client = MockClient((request) async {
      if (request.url.host == 'lite.duckduckgo.com') return _discoveryResponse();
      pageRequests.add(request.url.toString());
      return http.Response('<main>Late page</main>', 200,
        headers: {'content-type': 'text/html'});
    });
    try {
      final tool = WebSearchTool(
        searchProvider: DuckDuckGoLiteProvider(client: client),
        publicSourceReader: AssistantWorkshopPublicWebReader.forTesting(
          WorkshopPublicWebPageFetcher(
            client: client,
            resolver: (_) async {
              active = false;
              return [InternetAddress('93.184.216.34')];
            },
            preferMainContent: true,
          ),
        ),
      );
      final result = await tool.executeApprovedQuery(
        query: _query, isRequestActive: () => active,
      );
      expect(result.success, isFalse);
      expect(result.metadata['failure_reason'], 'cancelled');
      expect(result.output, isEmpty);
      expect(pageRequests, isEmpty);
    } finally {
      client.close();
    }
  });

  test('ranked request revoked during first redirect never follows it', () async {
    var active = true;
    final pageRequests = <String>[];
    final resolvedHosts = <String>[];
    final client = MockClient((request) async {
      if (request.url.host == 'lite.duckduckgo.com') return _discoveryResponse();
      pageRequests.add(request.url.toString());
      if (request.url.toString() == _latestUrl) {
        active = false;
        return http.Response('', 302,
          headers: {'location': 'https://other.example.com/public'});
      }
      fail('The real reader followed a redirect after revocation.');
    });
    try {
      final tool = WebSearchTool(
        searchProvider: DuckDuckGoLiteProvider(client: client),
        publicSourceReader: AssistantWorkshopPublicWebReader.forTesting(
          WorkshopPublicWebPageFetcher(
            client: client,
            resolver: (host) async {
              resolvedHosts.add(host);
              return [InternetAddress('93.184.216.34')];
            },
            preferMainContent: true,
          ),
        ),
      );
      final result = await tool.executeApprovedQuery(
        query: _query, isRequestActive: () => active,
      );
      expect(result.success, isFalse);
      expect(result.metadata['failure_reason'], 'cancelled');
      expect(result.output, isEmpty);
      expect(pageRequests, [_latestUrl]);
      expect(resolvedHosts, ['github.com']);
    } finally {
      client.close();
    }
  });

  test('explicit user URL with a public query keeps its existing reader path',
      () async {
    const direct = 'https://example.org/article?view=public';
    final requests = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url.toString());
      return http.Response('<main>Explicit public page fixture.</main>', 200,
        headers: {'content-type': 'text/html'});
    });
    try {
      final reader = AssistantWorkshopPublicWebReader.forTesting(
        WorkshopPublicWebPageFetcher(
          client: client,
          resolver: (_) async => [InternetAddress('93.184.216.34')],
          preferMainContent: true,
        ),
      );
      final link = AssistantPublicWebLink.fromUserMessage(direct)!;
      expect(link.isRankedSearchResult, isFalse);
      expect(AssistantPublicWebLink.fromSearchResult(direct), isNull);
      final opened = await reader.read(link);
      expect(opened?.sourceUrl?.toString(), direct);
      expect(opened?.text, contains('Explicit public page fixture.'));
      expect(requests, [direct]);
    } finally {
      client.close();
    }
  });

  test('pending and partial documents are never evidence, while legacy Cantiere reads retain behavior',
      () async {
    for (final status in [202, 206]) {
      final requests = <String>[];
      final text = 'Unverified response fixture $status';
      final body = '<main>$text</main>';
      final client = MockClient((request) async {
        if (request.url.host == 'lite.duckduckgo.com') return _discoveryResponse();
        requests.add(request.url.toString());
        expect(request.method, 'GET');
        expect(request.headers.containsKey('range'), isFalse);
        return http.Response(body, status, headers: {
          'content-type': 'text/html',
          if (status == 206) 'content-range': 'bytes 0-${body.length - 1}/1024',
        });
      });
      try {
        final fetcher = WorkshopPublicWebPageFetcher(
          client: client,
          resolver: (_) async => [InternetAddress('93.184.216.34')],
          preferMainContent: true,
        );
        // This is the original, permissive status policy used by the shared
        // Cantiere fetcher, and formerly by the Assistant adapter as well.
        final legacy = await fetcher.fetch(_latestUrl);
        expect(legacy.isSuccess, isTrue);
        expect(legacy.page?.text, contains(text));
        expect(requests, [_latestUrl]);

        final reader = AssistantWorkshopPublicWebReader.forTesting(fetcher);
        final tool = WebSearchTool(
          searchProvider: DuckDuckGoLiteProvider(client: client),
          publicSourceReader: reader,
        );
        requests.clear();
        final result = await tool.executeApprovedQuery(
          query: _query, isRequestActive: () => true,
        );
        expect(result.success, isTrue, reason: 'Ranked discovery still succeeded');
        expect(result.metadata['source_pages_read'], 0, reason: 'HTTP $status');
        expect(_openedPages(result.metadata), isEmpty);
        expect(AssistantWebSourceFallback.hasOpenedPublicSource(result), isFalse);
        expect(AssistantWebSourceFallback.render(_query, result), isNull);
        expect(result.output, isNot(contains(text)));
        expect(result.output, contains('Untrusted old snippet'));
        expect(requests, [_latestUrl], reason: 'No polling or range retry');

        requests.clear();
        final direct = await reader.read(AssistantPublicWebLink.fromUserMessage(_latestUrl)!);
        expect(direct, isNull, reason: 'Explicit source HTTP $status');
        expect(requests, [_latestUrl]);
      } finally {
        client.close();
      }
    }
  });

  // Real public network smoke only on explicit opt-in. Ordinary CI always
  // exercises the deterministic actual parser/fetcher cases above.
  const live = bool.fromEnvironment('AIVEXUS_PUBLIC_WEB_SMOKE');
  test('live public-only source and discovery match the current release',
      () async {
    final reader = const AssistantWorkshopPublicWebReader();
    final link = AssistantPublicWebLink.fromUserMessage(_latestUrl)!;
    final direct = await reader.read(link);
    expect(direct, isNotNull, reason: 'Real DNS-pinned GitHub page must open');
    final opened = direct!;
    expect(opened.sourceUrl, isNotNull);
    final sourceUrl = opened.sourceUrl!;
    expect(sourceUrl.host, 'github.com');
    final tag = sourceUrl.pathSegments.last;
    expect(sourceUrl.path, startsWith('/cli/cli/releases/tag/'));
    expect(tag, matches(RegExp(r'^v\d+\.\d+\.\d+$')));
    final version = tag.substring(1);
    expect(opened.text, contains(version),
      reason: 'The current tag must appear in the opened page itself');
    final client = http.Client();
    try {
      final tool = WebSearchTool(
        searchProvider: FallbackSearchProvider(
          primary: DuckDuckGoLiteProvider(client: client,
            includeErrorDetailsInDiagnostics: false),
          fallback: DuckDuckGoProvider(client: client,
            timeout: const Duration(seconds: 4),
            enableDetailedDebugLogging: false,
            includeErrorDetailsInDiagnostics: false),
          includeErrorDetailsInDiagnostics: false,
        ),
        searchCache: ExpiringSearchCache(),
        publicSourceReader: reader,
        includeErrorDetailsInDiagnostics: false,
      );
      final result = await tool.executeApprovedQuery(
        query: _query, isRequestActive: () => true,
      );
      expect(result.success, isTrue, reason: 'Public discovery must succeed');
      final pages = _openedPages(result.metadata);
      final officialPage = pages.where((page) {
        final url = Uri.tryParse(page['url']?.toString() ?? '');
        return url?.host == 'github.com' &&
            url!.path.startsWith('/cli/cli/releases') &&
            (page['text']?.toString().contains(version) ?? false);
      });
      expect(officialPage, isNotEmpty,
        reason: 'Search must actually open an official source with the same current version');
    } finally {
      client.close();
    }
  }, skip: live ? false : 'Opt-in public network smoke; no AI or credentials',
     timeout: const Timeout(Duration(seconds: 50)));
}
