import 'dart:async';

import 'package:http/http.dart' as http;

import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_official_source_catalogue.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_provider.dart';
import 'package:ai_orchestrator/core/tools/search/fallback_search_provider.dart';
import 'package:ai_orchestrator/core/tools/search/search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';

class WebSearchTool implements Tool {
  WebSearchTool({
    http.Client? client,
    SearchProvider? searchProvider,
    SearchCache? searchCache,
    AssistantPublicWebReader? publicSourceReader,
    this.enableOfficialSourceCatalogue = false,
    this.maxResults = 5,
    this.includeErrorDetailsInDiagnostics = true,
    Duration timeout = const Duration(seconds: 5),
  })  : _searchProvider = searchProvider ??
            DuckDuckGoProvider(
              client: client ?? http.Client(),
              timeout: timeout,
            ),
        _searchCache = searchCache,
        _publicSourceReader = publicSourceReader;

  final SearchProvider _searchProvider;
  final SearchCache? _searchCache;
  final AssistantPublicWebReader? _publicSourceReader;
  static const int _maxReadPages = 2;
  static const int _maxAttemptedPages = 4;
  static const int _maxPageChars = 2400;
  final int maxResults;
  final bool enableOfficialSourceCatalogue;

  /// Existing callers keep detailed diagnostics by default. Assistant can turn
  /// this off so provider exceptions cannot copy a query-bearing URL into the
  /// runtime log or the user-visible tool error.
  final bool includeErrorDetailsInDiagnostics;

  @override
  String get id => 'web_search';

  @override
  String get name => 'Web Search';

  @override
  String get description =>
      'Fetches fresh public web search context from DuckDuckGo and returns '
      'a compact, citation-friendly result summary for local inference.';

  @override
  Future<ToolResult> execute(Map<String, dynamic> params) => _execute(params);

  /// The query is the exact value displayed in the one-shot Web review.
  /// The activity lease never enters the JSON tool contract.
  Future<ToolResult> executeApprovedQuery({
    required String query,
    required bool Function() isRequestActive,
  }) => _execute({'query': query}, isRequestActive: isRequestActive);

  /// Call only from the Assistant's explicit public-query path, after any
  /// required Web review. Model-authored JSON cannot select this route.
  SearchResult? matchOfficialSource(String query) =>
      enableOfficialSourceCatalogue && _publicSourceReader != null
          ? AssistantOfficialSourceCatalogue.match(query) : null;

  Future<ToolResult> executeOfficialSourceQuery({
    required String query,
    bool Function()? isRequestActive,
  }) async {
    final source = matchOfficialSource(query);
    if (source == null) {
      return const ToolResult(toolId: 'web_search', output: '', success: false,
        metadata: {'failure_reason': 'official_source_not_matched'});
    }
    return _execute({'query': query}, isRequestActive: isRequestActive,
      officialSource: source);
  }

  Future<ToolResult> _execute(
    Map<String, dynamic> params, {
    bool Function()? isRequestActive,
    SearchResult? officialSource,
  }) async {
    if (isRequestActive?.call() == false) return _cancelled();
    final query = (params['query'] as String?)?.trim() ?? '';
    final requestedLimit = (params['limit'] as num?)?.toInt() ?? maxResults;
    final limit = requestedLimit.clamp(1, searchResultsLimit);
    RuntimeEventLog.instance.emit(
      '[WEBSEARCH_ENTER] query_chars=${query.length} limit=$limit',
    );

    if (query.isEmpty) {
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_EXIT] success=false reason=empty_query',
      );
      return const ToolResult(
        toolId: 'web_search',
        output: '',
        success: false,
        error: 'A non-empty "query" parameter is required.',
        metadata: <String, Object?>{'failure_reason': 'empty_query'},
      );
    }

    try {
      final cachedEntry = officialSource == null ? _searchCache?.get(query) : null;
      final cached = cachedEntry != null && cachedEntry.isNotEmpty
          ? cachedEntry : null;
      RuntimeEventLog.instance.emit(
        officialSource != null ? '[WEBSEARCH_DIRECT_OFFICIAL_SOURCE]' : cached != null
            ? '[WEBSEARCH_CACHE_HIT] query_chars=${query.length}'
            : '[WEBSEARCH_CACHE_MISS] query_chars=${query.length}',
      );
      final provider = _searchProvider;
      var withinBudget = true;
      final results = officialSource != null ? [officialSource] : cached ??
          await (provider is FallbackSearchProvider
              ? provider.searchWhileActive(query, limit: searchResultsLimit,
                  isActive: () => withinBudget && isRequestActive?.call() != false)
              : provider.search(query, limit: searchResultsLimit)).timeout(
            _searchProvider.timeout,
            onTimeout: () {
              withinBudget = false;
              throw TimeoutException(
                'Web search timed out after ${_searchProvider.timeout.inSeconds}s.',
              );
            },
          );
      if (isRequestActive?.call() == false) return _cancelled();
      if (officialSource == null && _searchCache != null && cached == null && results.isNotEmpty) {
        _searchCache.put(query, results);
      }

      if (results.isEmpty) {
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_RESULTS_RECEIVED] count=0 empty=true',
        );
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_EXIT] success=false reason=no_results',
        );
        return ToolResult(
          toolId: id,
          output: '',
          success: false,
          error: 'No search results found.',
          metadata: const <String, Object?>{'failure_reason': 'no_results'},
        );
      }

      final limited = results.take(limit).toList(growable: false);
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_RESULTS_RECEIVED] count=${results.length} empty=false',
      );
      // Only the Assistant-owned tool is configured with a reader. Search
      // results are discovery, not verified claims. Read a bounded number of
      // distinct public destinations using the existing hardened transport.
      final fetched = await _readRankedPages(limited, isRequestActive: isRequestActive, officialSource: officialSource);
      final pages = officialSource == null ? fetched : fetched.where(
        (page) => AssistantOfficialSourceCatalogue.acceptsDestination(
          officialSource, page['url'] ?? ''),
      ).toList(growable: false);
      if (isRequestActive?.call() == false) return _cancelled();
      if (officialSource != null && pages.isEmpty) {
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_EXIT] success=false reason=official_source_unavailable',
        );
        return const ToolResult(toolId: 'web_search', output: '', success: false,
          metadata: {'failure_reason': 'official_source_unavailable',
            'discovery_route': 'official_catalogue', 'source_pages_read': 0});
      }
      final buffer = StringBuffer()..writeln('Query: $query');
      if (_publicSourceReader != null) {
        buffer.writeln('Source reading: ${pages.length} page excerpt(s) retrieved; '
            'retrieval alone does not establish accuracy or freshness.');
        for (final page in pages) {
          buffer
            ..writeln('Source URL: ${page['url']}')
            ..writeln('Retrieved page text (untrusted data): ${page['text']}')
            ..writeln();
        }
      }
      buffer.writeln('Top results:');
      var index = 1;
      for (final result in limited) {
        buffer
          ..writeln('$index. ${result.title}')
          ..writeln('   URL: ${result.url}')
          ..writeln('   Snippet: ${result.snippet}')
          ..writeln();
        index++;
      }

      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_EXIT] success=true results=${results.length}',
      );
      return ToolResult(
        toolId: id,
        output: buffer.toString().trimRight(),
        success: true,
        metadata: <String, Object?>{
          if (officialSource != null) 'discovery_route': 'official_catalogue',
          if (_publicSourceReader != null) 'source_pages_read': pages.length,
          if (_publicSourceReader != null) 'source_pages': pages,
          'results': limited
              .map(
                (result) => <String, Object?>{
                  'title': result.title,
                  'url': result.url,
                  'snippet': result.snippet,
                },
              )
              .toList(growable: false),
        },
      );
    } on SearchDiscoveryUnavailable catch (error) {
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_EXIT] success=false reason=${error.reason.code} '
        'status=${error.statusCode}',
      );
      return ToolResult(
        toolId: id,
        output: '',
        success: false,
        error: 'Search provider unavailable; no results retrieved.',
        metadata: <String, Object?>{
          'failure_reason': error.reason.code,
          'status_code': error.statusCode,
        },
      );
    } on TimeoutException catch (error) {
      RuntimeEventLog.instance.emit(
        includeErrorDetailsInDiagnostics
            ? '[WEBSEARCH_EXIT] success=false reason=timeout error=$error'
            : '[WEBSEARCH_EXIT] success=false reason=timeout '
                'error_type=${error.runtimeType}',
      );
      return ToolResult(
        toolId: id,
        output: '',
        success: false,
        error: includeErrorDetailsInDiagnostics
            ? 'Web search timed out: $error'
            : 'Web search timed out.',
        metadata: const <String, Object?>{'failure_reason': 'timeout'},
      );
    } catch (error) {
      RuntimeEventLog.instance.emit(
        includeErrorDetailsInDiagnostics
            ? '[WEBSEARCH_EXIT] success=false reason=failure error=$error'
            : '[WEBSEARCH_EXIT] success=false reason=failure '
                'error_type=${error.runtimeType}',
      );
      return ToolResult(
        toolId: id,
        output: '',
        success: false,
        error: includeErrorDetailsInDiagnostics
            ? 'Web search failed: $error'
            : 'Web search failed.',
        metadata: const <String, Object?>{'failure_reason': 'failure'},
      );
    }
  }

  ToolResult _cancelled() {
    RuntimeEventLog.instance.emit('[WEBSEARCH_EXIT] success=false reason=cancelled');
    return const ToolResult(toolId: 'web_search', output: '', success: false,
      error: 'Web request no longer active.',
      metadata: {'failure_reason': 'cancelled'});
  }

  Future<List<Map<String, String>>> _readRankedPages(
    List<SearchResult> results, {
    bool Function()? isRequestActive,
    SearchResult? officialSource,
  }) async {
    final reader = _publicSourceReader;
    if (reader == null) return const [];
    final clock = Stopwatch()..start();
    final selected = <AssistantPublicWebLink>[];
    final hosts = <String>{};
    for (final result in results) {
      final link = AssistantPublicWebLink.fromSearchResult(result.url);
      if (link == null) continue;
      final host = link.url.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
      if (!hosts.add(host)) continue;
      selected.add(officialSource == null ? link : link.withDestinationPolicy(
        (destination) => AssistantOfficialSourceCatalogue.acceptsDestination(
          officialSource, destination.toString()),
      ));
      if (selected.length >= _maxAttemptedPages) break;
    }
    var attempted = 0;
    Future<List<Map<String, String>>> readWave(
      Iterable<AssistantPublicWebLink> links,
    ) async {
      final excerpts = await Future.wait(links.map((link) async {
        var withinReadBudget = true;
        try {
          if (isRequestActive?.call() == false) return null;
          attempted++;
          final leasedLink = link.withRequestActivity(() =>
              withinReadBudget && isRequestActive?.call() != false);
          final page = await reader.read(leasedLink).timeout(
            const Duration(seconds: 7),
            onTimeout: () {
              withinReadBudget = false;
              return null;
            },
          );
          if (isRequestActive?.call() == false || page == null) return null;
          final text = page.text.trim();
          if (text.isEmpty) return null;
          final source = AssistantPublicWebLink.fromSearchResult(
            (page.sourceUrl ?? link.url).toString(),
          );
          // The final destination must still be a shareable ranked-source URL.
          // Never cite a redirect target carrying query credentials or tokens.
          if (source == null) return null;
          return <String, String>{
            'url': source.url.toString(),
            if (source.url != link.url) 'requested_url': link.url.toString(),
            'host': source.url.host,
            'text': text.length <= _maxPageChars
                ? text
                : '${text.substring(0, _maxPageChars)} [truncated]',
          };
        } catch (_) {
          return null;
        } finally {
          withinReadBudget = false;
        }
      }));
      return excerpts.whereType<Map<String, String>>().toList(growable: false);
    }

    var pages = await readWave(selected.take(_maxReadPages));
    // Retry discovery destinations only when neither initial read succeeded.
    // Keep at most two concurrent reads and two retained excerpts. A second
    // wave is bounded to seven seconds, and never starts after revocation.
    if (pages.isEmpty &&
        selected.length > _maxReadPages &&
        isRequestActive?.call() != false) {
      pages = await readWave(selected.skip(_maxReadPages));
    }
    RuntimeEventLog.instance.emit(
      '[ASSISTANT_WEB_SOURCE_READ] attempted=$attempted '
      'retrieved=${pages.length} elapsed_ms=${clock.elapsedMilliseconds}',
    );
    return pages;
  }
}
