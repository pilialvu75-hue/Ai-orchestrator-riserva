import 'dart:io';

import 'package:ai_orchestrator/core/tools/search/expiring_search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('global search registration uses existing bounded cache', () {
    final source = File('lib/injection_container.dart').readAsStringSync();
    expect(source, contains(
      'sl.registerLazySingleton<SearchCache>(() => ExpiringSearchCache());',
    ));
  });

  test('default cache evicts old queries and expires hits after three minutes', () {
    var now = DateTime(2026, 11, 30);
    final cache = ExpiringSearchCache(now: () => now);
    const results = [
      SearchResult(title: 'Example', url: 'https://example.test', snippet: 'Result'),
    ];
    for (var i = 0; i < 64; i++) {
      cache.put('query $i', results);
    }
    expect(cache.get('query 0'), isNotNull);
    cache.put('query 64', results);
    expect(cache.get('query 1'), isNull);
    expect(cache.get('query 0'), isNotNull);
    now = now.add(const Duration(minutes: 3));
    expect(cache.get('query 0'), isNull);
    expect(cache.get('query 64'), isNull);
  });
}
