import 'dart:async';

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';

/// Tries a general Web provider first and falls back to a secondary provider
/// when the primary fails or returns no usable results.
final class FallbackSearchProvider implements SearchProvider {
  FallbackSearchProvider({
    required SearchProvider primary,
    required SearchProvider fallback,
    this.includeErrorDetailsInDiagnostics = true,
  })  : _primary = primary,
        _fallback = fallback;

  final SearchProvider _primary;
  final SearchProvider _fallback;

  /// Existing callers keep detailed diagnostics by default. Assistant can turn
  /// this off so provider exceptions cannot copy query-bearing URLs into logs.
  final bool includeErrorDetailsInDiagnostics;

  @override
  Duration get timeout => _primary.timeout + _fallback.timeout;

  @override
  Future<List<SearchResult>> search(
    String query, {
    int limit = 5,
  }) => searchWhileActive(query, limit: limit);

  /// Keep an approved query's lifetime across provider boundaries.
  /// A timed-out HTTP future may still finish; never start a second request
  /// after the caller has cancelled or revoked the original permission.
  Future<List<SearchResult>> searchWhileActive(
    String query, {
    int limit = 5,
    bool Function()? isActive,
  }) async {
    if (isActive?.call() == false) return const [];
    Object? primaryError;

    try {
      final primaryResults = await _primary.search(query, limit: limit).timeout(_primary.timeout);
      if (isActive?.call() == false) return const [];
      if (primaryResults.isNotEmpty) {
        RuntimeEventLog.instance.emit(
          '[WEBSEARCH_PROVIDER_RESULT] route=primary '
          'results=${primaryResults.length}',
        );
        return primaryResults;
      }
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_PROVIDER_FALLBACK] reason=primary_empty',
      );
    } on SearchDiscoveryUnavailable catch (error) {
      // A challenge, access refusal or rate-limit must not be retried by
      // automatically turning to another endpoint of the same provider.
      // An independently configured provider can be selected explicitly.
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_PROVIDER_FAILURE] reason=${error.reason.code} action=stop',
      );
      rethrow;
    } catch (error) {
      primaryError = error;
      RuntimeEventLog.instance.emit(
        includeErrorDetailsInDiagnostics
            ? '[WEBSEARCH_PROVIDER_FALLBACK] reason=primary_error error=$error'
            : '[WEBSEARCH_PROVIDER_FALLBACK] reason=primary_error '
                'error_type=${error.runtimeType}',
      );
    }

    if (isActive?.call() == false) return const [];
    try {
      final fallbackResults = await _fallback.search(query, limit: limit).timeout(_fallback.timeout);
      if (isActive?.call() == false) return const [];
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_PROVIDER_RESULT] route=fallback '
        'results=${fallbackResults.length}',
      );
      return fallbackResults;
    } on SearchDiscoveryUnavailable catch (error) {
      RuntimeEventLog.instance.emit(
        '[WEBSEARCH_PROVIDER_FAILURE] reason=${error.reason.code} action=stop',
      );
      rethrow;
    } catch (fallbackError) {
      RuntimeEventLog.instance.emit(
        includeErrorDetailsInDiagnostics
            ? '[WEBSEARCH_PROVIDER_FAILURE] '
                'primary_error=${primaryError ?? 'none'} '
                'fallback_error=$fallbackError'
            : '[WEBSEARCH_PROVIDER_FAILURE] '
                'primary_error_type=${primaryError?.runtimeType ?? 'none'} '
                'fallback_error_type=${fallbackError.runtimeType}',
      );
      if (!includeErrorDetailsInDiagnostics) {
        if (primaryError == null && fallbackError is TimeoutException) {
          throw TimeoutException('Search fallback timed out.');
        }
        throw StateError('Search providers failed.');
      }
      if (primaryError != null) {
        throw StateError(
          'Both search providers failed. Primary: $primaryError; '
          'fallback: $fallbackError',
        );
      }
      rethrow;
    }
  }
}
