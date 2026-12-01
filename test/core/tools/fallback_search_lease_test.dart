import 'dart:async';

import 'package:ai_orchestrator/core/tools/search/fallback_search_provider.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:flutter_test/flutter_test.dart';

class _Provider implements SearchProvider {
  _Provider(this.run, {this.timeout = const Duration(seconds: 1)});
  final Future<List<SearchResult>> Function() run;
  int calls = 0;
  @override
  final Duration timeout;
  @override
  Future<List<SearchResult>> search(String query, {int limit = 5}) {
    calls++;
    return run();
  }
}

const _hit = SearchResult(
  title: 'Source', url: 'https://example.test/article', snippet: 'Evidence',
);

void main() {
  test('revoked approved query cannot enter the second provider', () async {
    final pending = Completer<List<SearchResult>>();
    final primary = _Provider(() => pending.future);
    final secondary = _Provider(() async => [_hit]);
    final tool = WebSearchTool(searchProvider: FallbackSearchProvider(
      primary: primary, fallback: secondary,
    ));
    var active = true;
    final result = tool.executeApprovedQuery(
      query: 'Public topic', isRequestActive: () => active,
    );
    expect(primary.calls, 1);
    active = false;
    pending.complete([]);
    expect((await result).metadata['failure_reason'], 'cancelled');
    expect(secondary.calls, 0);
  });

  test('stalled primary does not consume the entire fallback budget', () async {
    final pending = Completer<List<SearchResult>>();
    final primary = _Provider(() => pending.future,
        timeout: const Duration(milliseconds: 10));
    final secondary = _Provider(() async => [_hit]);
    final provider = FallbackSearchProvider(
      primary: primary, fallback: secondary,
    );
    expect(await provider.search('Public topic'), [_hit]);
    expect(secondary.calls, 1);
    pending.complete([]);
  });

  test('private errors are not propagated by redacted fallback', () async {
    final provider = FallbackSearchProvider(
      primary: _Provider(() async => throw StateError('secret-query-one')),
      fallback: _Provider(() async => throw StateError('secret-query-two')),
      includeErrorDetailsInDiagnostics: false,
    );
    await expectLater(provider.search('Private test input'),
      throwsA(predicate<Object>((error) =>
        !error.toString().contains('secret-query'))));
  });
}
