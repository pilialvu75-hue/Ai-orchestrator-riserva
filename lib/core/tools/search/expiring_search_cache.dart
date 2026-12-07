import 'dart:collection';

import 'package:ai_orchestrator/core/tools/search/search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';

/// Small in-memory cache for fresh Assistant Web results.
///
/// Time-sensitive Assistant queries must not live for the entire app process:
/// weather, news, prices and scores can become stale quickly. This cache keeps
/// only a bounded number of entries and expires them after [ttl].
final class ExpiringSearchCache implements SearchCache {
  ExpiringSearchCache({
    this.ttl = const Duration(minutes: 3),
    this.maxEntries = 64,
    this.maxTextBytes = 512 * 1024,
    DateTime Function()? now,
  })  : assert(!ttl.isNegative),
        assert(maxEntries > 0),
        assert(maxTextBytes > 0),
        _now = now ?? DateTime.now;

  final Duration ttl;
  final int maxEntries;
  /// Conservative UTF-16 text-storage budget, not total Dart heap size.
  final int maxTextBytes;
  int _textBytes = 0;
  final DateTime Function() _now;
  final LinkedHashMap<String, _ExpiringSearchCacheEntry> _entries =
      LinkedHashMap<String, _ExpiringSearchCacheEntry>();

  String _normalize(String query) => query.trim().toLowerCase();

  @override
  List<SearchResult>? get(String query) {
    final key = _normalize(query);
    final entry = _entries.remove(key);
    if (entry == null) return null;

    final age = _now().difference(entry.createdAt);
    if (age.isNegative || age >= ttl) {
      _textBytes -= entry.textBytes;
      return null;
    }

    // Reinsert a hit so the map also acts as a tiny LRU cache.
    _entries[key] = entry;
    return entry.results;
  }

  @override
  void put(String query, List<SearchResult> results) {
    final key = _normalize(query);
    if (key.isEmpty) return;

    final previous = _entries.remove(key);
    if (previous != null) _textBytes -= previous.textBytes;
    final now = _now();
    final expired = _entries.keys.where((candidate) {
      final age = now.difference(_entries[candidate]!.createdAt);
      return age.isNegative || age >= ttl;
    }).toList(growable: false);
    for (final candidate in expired) {
      _textBytes -= _entries.remove(candidate)!.textBytes;
    }

    var textBytes = key.length * 2;
    for (final result in results) {
      textBytes += 2 * (result.title.length + result.url.length + result.snippet.length);
      if (textBytes > maxTextBytes) return;
    }
    if (textBytes > maxTextBytes) return;
    _entries[key] = _ExpiringSearchCacheEntry(
      createdAt: now,
      results: List<SearchResult>.unmodifiable(results),
      textBytes: textBytes,
    );
    _textBytes += textBytes;

    while (_entries.length > maxEntries || _textBytes > maxTextBytes) {
      _textBytes -= _entries.remove(_entries.keys.first)!.textBytes;
    }
  }

  @override
  void clear() {
    _entries.clear();
    _textBytes = 0;
  }
}

final class _ExpiringSearchCacheEntry {
  const _ExpiringSearchCacheEntry({
    required this.createdAt,
    required this.results,
    required this.textBytes,
  });

  final DateTime createdAt;
  final List<SearchResult> results;
  final int textBytes;
}
