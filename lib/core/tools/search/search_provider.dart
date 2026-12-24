import 'package:meta/meta.dart';

const int searchResultsLimit = 8;

@immutable
class SearchResult {
  const SearchResult({
    required this.title,
    required this.url,
    required this.snippet,
  });

  final String title;
  final String url;
  final String snippet;
}

/// A provider did not return a usable discovery response and explicitly asks
/// clients to stop. Never retry a challenge/rate-limit through another route
/// to the same service or interpret a pending receipt as search results.
enum SearchDiscoveryUnavailableReason {
  challenge('provider_challenge'),
  nonterminal('provider_nonterminal'),
  rateLimited('provider_rate_limit'),
  quotaExhausted('provider_quota_exhausted'),
  accessDenied('provider_access_denied');

  const SearchDiscoveryUnavailableReason(this.code);
  final String code;
}

final class SearchDiscoveryUnavailable implements Exception {
  const SearchDiscoveryUnavailable(this.reason, {required this.statusCode});

  final SearchDiscoveryUnavailableReason reason;
  final int statusCode;

  @override
  String toString() => 'Search discovery unavailable: ${reason.code} (HTTP $statusCode).';
}

abstract class SearchProvider {
  Duration get timeout;

  Future<List<SearchResult>> search(
    String query, {
    int limit = 5,
  });
}
