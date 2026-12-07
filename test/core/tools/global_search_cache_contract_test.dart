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

  test('text budget evicts LRU and skips oversized payloads without truncating results', () {
    final cache = ExpiringSearchCache(maxTextBytes: 100);
    const small = [SearchResult(title: 'title', url: 'https://x.test', snippet: 'data')];
    cache.put('a', small);
    cache.put('b', small);
    expect(cache.get('a'), isNotNull);
    cache.put('c', small);
    expect(cache.get('b'), isNull);
    expect(cache.get('a'), isNotNull);
    expect(cache.get('c'), isNotNull);
    cache.put('a', [SearchResult(title: 'oversized', url: 'https://x.test',
      snippet: List.filled(500, 'x').join())]);
    expect(cache.get('a'), isNull);
    expect(cache.get('c'), isNotNull);
    cache.clear();
    cache.put('d', small);
    cache.put('e', small);
    expect(cache.get('d'), isNotNull);
    expect(cache.get('e'), isNotNull);
  });

  test('clock rollback cannot make stale results fresh indefinitely', () {
    var now = DateTime(2026, 12, 1, 10);
    final cache = ExpiringSearchCache(now: () => now);
    const hit = [SearchResult(title: 'x', url: 'https://x.test', snippet: 'x')];
    cache.put('query', hit);
    now = now.subtract(const Duration(hours: 1));
    expect(cache.get('query'), isNull);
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
