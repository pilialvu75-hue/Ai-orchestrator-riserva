import 'dart:async';

import 'package:http/http.dart' as http;

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';

/// Keyless general Web search backed by DuckDuckGo's non-JavaScript Lite
/// results page.
///
/// Unlike the Instant Answer endpoint, Lite exposes ordinary ranked Web links.
/// Parsing is deliberately small and defensive: if DuckDuckGo changes markup,
/// returns a challenge, or the request fails, callers can distinguish explicit
/// access restrictions from an ordinary empty/failing search.
final class DuckDuckGoLiteProvider implements SearchProvider {
  DuckDuckGoLiteProvider({
    http.Client? client,
    this.timeout = const Duration(seconds: 6),
    this.includeErrorDetailsInDiagnostics = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;

  @override
  final Duration timeout;

  /// When false, exception text is not copied into RuntimeEventLog because an
  /// HTTP exception can contain the request URI.
  final bool includeErrorDetailsInDiagnostics;

  @override
  Future<List<SearchResult>> search(
    String query, {
    int limit = 5,
  }) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty) return const <SearchResult>[];

    final clampedLimit = limit.clamp(1, searchResultsLimit);
    // DuckDuckGo Lite's search form is submitted with POST. Keeping the query
    // in the form body also prevents it from being copied into request URIs and
    // URI-bearing HTTP exception messages.
    final uri = Uri.https('lite.duckduckgo.com', '/lite/');

    RuntimeEventLog.instance.emit(
      '[WEBSEARCH_PROVIDER_SELECTED] provider=duckduckgo_lite '
      'limit=$clampedLimit',
    );
    RuntimeEventLog.instance.emit(
      '[WEBSEARCH_HTTP_BEGIN] host=${uri.host} path=${uri.path} method=POST',
    );

    final stopwatch = Stopwatch()..start();
    try {
      final response = await _client
          .post(
            uri,
            headers: const <String, String>{
              'Accept': 'text/html,application/xhtml+xml',
              'Accept-Language': 'en-US,en;q=0.9',
              'Referer': 'https://lite.duckduckgo.com/',
              'Sec-Fetch-Dest': 'document',
              'Sec-Fetch-Mode': 'navigate',
              'Sec-Fetch-Site': 'same-origin',
              'Sec-Fetch-User': '?1',
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36',
            },
            body: <String, String>{
              'q': normalizedQuery,
              'b': '',
            },
          )
          .timeout(
            timeout,
            onTimeout: () => throw TimeoutException(
              'DuckDuckGo Lite timed out after ${timeout.inSeconds}s.',
            ),
          );

      stopwatch.stop();
      final body = response.body;
      final results = _parseResults(body, limit: clampedLimit);
      // A challenge is not a successful empty search. HTTP 202 can be a
      // challenge or a pending/nonterminal receipt; neither permits parsing
      // results or retrying the same service.
      final unavailableReason = _looksBlocked(body, hasResults: results.isNotEmpty)
          ? SearchDiscoveryUnavailableReason.challenge
          : switch (response.statusCode) {
              202 => SearchDiscoveryUnavailableReason.nonterminal,
              429 => SearchDiscoveryUnavailableReason.rateLimited,
              403 => SearchDiscoveryUnavailableReason.accessDenied,
              _ => null,
            };
      if (unavailableReason != null) {
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_HTTP_FAILURE] provider=duckduckgo_lite '
          'status=${response.statusCode} reason=${unavailableReason.code} '
          'elapsed_ms=${stopwatch.elapsedMilliseconds}',
        );
        throw SearchDiscoveryUnavailable(unavailableReason,
          statusCode: response.statusCode);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_HTTP_FAILURE] provider=duckduckgo_lite '
          'status=${response.statusCode} '
          'elapsed_ms=${stopwatch.elapsedMilliseconds}',
        );
        throw http.ClientException(
          'DuckDuckGo Lite returned HTTP ${response.statusCode}.',
          uri,
        );
      }

      RuntimeEventLog.instance.emit(
        '${results.isEmpty ? '[WEBSEARCH_HTTP_EMPTY]' : '[WEBSEARCH_HTTP_SUCCESS]'} '
        'provider=duckduckgo_lite '
        'status=${response.statusCode} '
        'elapsed_ms=${stopwatch.elapsedMilliseconds} '
        'results=${results.length}',
      );
      return results;
    } catch (error) {
      if (stopwatch.isRunning) stopwatch.stop();
      RuntimeEventLog.instance.emit(
        error is TimeoutException
            ? '[WEBSEARCH_HTTP_TIMEOUT] provider=duckduckgo_lite '
                'elapsed_ms=${stopwatch.elapsedMilliseconds} '
                'error_type=${error.runtimeType}'
            : includeErrorDetailsInDiagnostics
                ? '[WEBSEARCH_HTTP_FAILURE] provider=duckduckgo_lite '
                    'elapsed_ms=${stopwatch.elapsedMilliseconds} '
                    'error=$error'
                : '[WEBSEARCH_HTTP_FAILURE] provider=duckduckgo_lite '
                    'elapsed_ms=${stopwatch.elapsedMilliseconds} '
                    'error_type=${error.runtimeType}',
      );
      rethrow;
    }
  }

  static List<SearchResult> _parseResults(
    String html, {
    required int limit,
  }) {
    final snippets = RegExp(
      r'''<td\b[^>]*class\s*=\s*["'][^"']*\bresult-snippet\b[^"']*["'][^>]*>([\s\S]*?)</td>''',
      caseSensitive: false,
    )
        .allMatches(html)
        .map((match) => _cleanHtml(match.group(1) ?? ''))
        .toList(growable: false);

    final results = <SearchResult>[];
    final anchorPattern = RegExp(
      r'''<a\b([^>]*)>([\s\S]*?)</a>''',
      caseSensitive: false,
    );

    for (final match in anchorPattern.allMatches(html)) {
      if (results.length >= limit) break;

      final attributes = match.group(1) ?? '';
      final className = _attribute(attributes, 'class');
      if (className == null ||
          !className.toLowerCase().split(RegExp(r'\s+')).contains('result-link')) {
        continue;
      }

      final rawHref = _attribute(attributes, 'href');
      final title = _cleanHtml(match.group(2) ?? '');
      final url = _destinationUrl(rawHref);
      if (title.isEmpty || url == null) continue;

      final snippetIndex = results.length;
      final snippet = snippetIndex < snippets.length
          ? snippets[snippetIndex]
          : title;

      results.add(
        SearchResult(
          title: title,
          url: url,
          snippet: snippet.isEmpty ? title : snippet,
        ),
      );
    }

    return List<SearchResult>.unmodifiable(results);
  }

  static String? _attribute(String attributes, String name) {
    final escapedName = RegExp.escape(name);
    final doubleQuoted = RegExp(
      '$escapedName\\s*=\\s*"([^"]*)"',
      caseSensitive: false,
    ).firstMatch(attributes);
    if (doubleQuoted != null) {
      return _decodeEntities(doubleQuoted.group(1) ?? '').trim();
    }

    final singleQuoted = RegExp(
      "$escapedName\\s*=\\s*'([^']*)'",
      caseSensitive: false,
    ).firstMatch(attributes);
    if (singleQuoted != null) {
      return _decodeEntities(singleQuoted.group(1) ?? '').trim();
    }

    return null;
  }

  static String? _destinationUrl(String? rawHref) {
    final href = rawHref?.trim();
    if (href == null || href.isEmpty) return null;

    Uri? uri = Uri.tryParse(href);
    if (uri == null) return null;

    if (!uri.hasScheme) {
      uri = Uri.parse('https://lite.duckduckgo.com').resolveUri(uri);
    }

    final redirectTarget = uri.queryParameters['uddg'];
    if (redirectTarget != null && redirectTarget.trim().isNotEmpty) {
      final target = Uri.tryParse(redirectTarget.trim());
      if (target != null && _isHttp(target)) {
        return target.toString();
      }
    }

    return _isHttp(uri) ? uri.toString() : null;
  }

  static bool _isHttp(Uri uri) =>
      uri.scheme.toLowerCase() == 'https' || uri.scheme.toLowerCase() == 'http';

  static bool _looksBlocked(String body, {required bool hasResults}) {
    // Match actual challenge form/container markup, not normal results that
    // discuss CAPTCHAs or the word "anomaly". A plain warning without results
    // is also sufficient evidence to stop; never attempt to solve it.
    final structural = RegExp(
      r'''<(?:form|div|input|img)\b[^>]*(?:challenge-form|anomaly-modal|anomaly\.js|captcha)''',
      caseSensitive: false,
    ).hasMatch(body);
    if (structural) return true;
    if (hasResults) return false;
    final lower = body.toLowerCase();
    return lower.contains('captcha') ||
        lower.contains('unusual traffic') ||
        lower.contains('challenge-form') ||
        lower.contains('anomaly-modal') ||
        lower.contains('bots use duckduckgo') ||
        lower.contains('automated traffic');
  }

  static String _cleanHtml(String value) {
    final withoutTags = value.replaceAll(RegExp(r'<[^>]+>'), ' ');
    return _decodeEntities(withoutTags)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _decodeEntities(String value) {
    var output = value
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');

    output = output.replaceAllMapped(
      RegExp(r'&#(x?[0-9a-fA-F]+);'),
      (match) {
        final token = match.group(1) ?? '';
        final isHex = token.startsWith('x') || token.startsWith('X');
        final digits = isHex ? token.substring(1) : token;
        final codePoint = int.tryParse(digits, radix: isHex ? 16 : 10);
        if (codePoint == null || codePoint < 0 || codePoint > 0x10FFFF) {
          return match.group(0) ?? '';
        }
        return String.fromCharCode(codePoint);
      },
    );

    return output;
  }
}
