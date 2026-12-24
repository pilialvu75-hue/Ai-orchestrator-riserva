import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_query_policy.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';

/// Candidate discovery adapter, deliberately not registered in app bootstraps.
/// The caller must explicitly select an access mode and supply the public-query
/// authorization callback. This is separate from LLM credentials and funding.
enum TavilySearchMode { keyless, keyed }

final class TavilySearchProvider implements SearchProvider {
  TavilySearchProvider({
    required http.Client client,
    required this.mode,
    required bool Function() isSelectedAndAuthorized,
    String? Function()? secureKey,
    bool Function()? keyedFreeOnlyConfirmed,
    this.timeout = const Duration(seconds: 8),
  }) : _client = client,
       _authorized = isSelectedAndAuthorized,
       _secureKey = secureKey,
       _keyedFreeOnlyConfirmed = keyedFreeOnlyConfirmed;

  final http.Client _client;
  final TavilySearchMode mode;
  final bool Function() _authorized;
  final String? Function()? _secureKey;
  final bool Function()? _keyedFreeOnlyConfirmed;
  SearchDiscoveryUnavailable? _blockedResponse;

  @override
  final Duration timeout;

  static final _endpoint = Uri.https('api.tavily.com', '/search');
  static const _maxResponseBytes = 512 * 1024;

  @override
  Future<List<SearchResult>> search(String query, {int limit = 5}) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return const [];
    // The existing Assistant public-query gate is mandatory even if a future
    // caller selects this adapter directly. Do not send history, generated
    // drafts, documents, private queries or prompt fragments.
    if (!_authorized() ||
        AssistantPublicQueryPolicy.admit(normalized) != normalized) {
      throw const SearchDiscoveryUnavailable(
        SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
    }
    final blocked = _blockedResponse;
    if (blocked != null) throw blocked;

    String? key;
    if (mode == TavilySearchMode.keyed) {
      if (_keyedFreeOnlyConfirmed?.call() != true) {
        throw const SearchDiscoveryUnavailable(
          SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
      }
      key = _secureKey?.call()?.trim();
      if (key == null || key.isEmpty) {
        throw const SearchDiscoveryUnavailable(
          SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
      }
    }

    final clamped = limit.clamp(1, searchResultsLimit);
    final request = http.Request('POST', _endpoint)
      ..followRedirects = false
      ..maxRedirects = 0
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (mode == TavilySearchMode.keyless)
          'X-Tavily-Access-Mode': 'keyless'
        else
          'Authorization': 'Bearer $key',
      })
      ..body = jsonEncode({
        'query': normalized,
        'search_depth': 'basic',
        'max_results': clamped,
        'topic': 'general',
        'auto_parameters': false,
        'include_answer': false,
        'include_raw_content': false,
        'include_images': false,
        'include_usage': true,
      });
    if (!_authorized() ||
        (mode == TavilySearchMode.keyed && _keyedFreeOnlyConfirmed?.call() != true)) {
      throw const SearchDiscoveryUnavailable(
        SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
    }
    RuntimeEventLog.instance.emit(
      '[WEBSEARCH_PROVIDER_SELECTED] provider=tavily mode=${mode.name}',
    );

    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(timeout);
    } on TimeoutException {
      throw TimeoutException('Search connection timed out.');
    } catch (_) {
      // Do not surface transport exceptions that could include credentials.
      throw const FormatException('Search connection failed.');
    }
    if (response.statusCode != 200) {
      final subscription = response.stream.listen((_) {});
      await subscription.cancel();
      final reason = switch (response.statusCode) {
        429 => SearchDiscoveryUnavailableReason.rateLimited,
        432 || 433 => SearchDiscoveryUnavailableReason.quotaExhausted,
        401 || 403 => SearchDiscoveryUnavailableReason.accessDenied,
        _ => SearchDiscoveryUnavailableReason.nonterminal,
      };
      final failure = SearchDiscoveryUnavailable(reason, statusCode: response.statusCode);
      // A limit/refusal never triggers a new account, different access mode,
      // retries or paid endpoint. Retain the block for this instance.
      _blockedResponse = failure;
      throw failure;
    }

    final bytes = <int>[];
    final clock = Stopwatch()..start();
    try {
      await for (final part in response.stream.timeout(timeout)) {
        if (!_authorized()) {
          throw const SearchDiscoveryUnavailable(
            SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
        }
        if (clock.elapsed > timeout || bytes.length + part.length > _maxResponseBytes) {
          throw const FormatException('Search response exceeds safe limits.');
        }
        bytes.addAll(part);
      }
    } on SearchDiscoveryUnavailable {
      rethrow;
    } on TimeoutException {
      throw TimeoutException('Search response timed out.');
    } catch (_) {
      throw const FormatException('Search response failed or exceeds safe limits.');
    }
    if (!_authorized()) {
      throw const SearchDiscoveryUnavailable(
        SearchDiscoveryUnavailableReason.accessDenied, statusCode: 0);
    }

    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const FormatException('Search response is not valid JSON.');
    }
    if (decoded is! Map || decoded['results'] is! List) {
      throw const FormatException('Search response did not contain results.');
    }
    final results = <SearchResult>[];
    final seen = <String>{};
    for (final item in decoded['results'] as List) {
      if (item is! Map) continue;
      final rawUrl = item['url'];
      final title = item['title'];
      final content = item['content'];
      if (rawUrl is! String || title is! String || content is! String) continue;
      final link = AssistantPublicWebLink.fromSearchResult(rawUrl);
      if (link == null || title.trim().isEmpty || !seen.add(link.url.toString())) continue;
      final snippet = content.trim();
      // Tavily content is discovery, not proof the app opened the source.
      // Ignore generated answer/raw_content fields; WebSearchTool separately
      // admits and opens ranked source URLs before treating them as evidence.
      results.add(SearchResult(
        url: link.url.toString(),
        title: _bounded(title.trim(), 240),
        snippet: _bounded(snippet.isEmpty ? title.trim() : snippet, 1000),
      ));
      if (results.length >= clamped) break;
    }
    RuntimeEventLog.instance.emit(
      '${results.isEmpty ? '[WEBSEARCH_HTTP_EMPTY]' : '[WEBSEARCH_HTTP_SUCCESS]'} '
      'provider=tavily results=${results.length}',
    );
    return List<SearchResult>.unmodifiable(results);
  }

  static String _bounded(String value, int max) =>
      value.length <= max ? value : value.substring(0, max);
}
