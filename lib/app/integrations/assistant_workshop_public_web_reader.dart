import 'package:ai_orchestrator/app_factory/workshop/workshop_safe_web_page_fetch_stack.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_public_web_page_fetcher.dart';
import 'package:flutter/foundation.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';

/// Adapter that REUSES Cantiere's DNS-pinned public Web reader.
///
/// It does not send the user's message, chat history, personal memory or model
/// prompts to the destination: only an admitted public URL is requested.
/// The page is untrusted and is returned solely as a short, labeled excerpt.
final class AssistantWorkshopPublicWebReader implements AssistantPublicWebReader {
  const AssistantWorkshopPublicWebReader() : _testFetcher = null;

  /// Inject only the fetcher's HTTP fixture boundary in deterministic tests.
  /// Production always uses the DNS-pinned, bounded stack below.
  @visibleForTesting
  const AssistantWorkshopPublicWebReader.forTesting(
    WorkshopPublicWebPageFetcher fetcher,
  ) : _testFetcher = fetcher;

  final WorkshopPublicWebPageFetcher? _testFetcher;

  @override
  Future<AssistantPublicWebExcerpt?> read(AssistantPublicWebLink link) async {
    final testFetcher = _testFetcher;
    if (testFetcher != null) return _read(testFetcher, link);
    final stack = WorkshopSafeWebPageFetchStack.create(
      timeout: const Duration(seconds: 6),
      // Modern public pages often exceed the old 96 KiB cap.
      // Keep a finite body budget and the existing DNS-pinned transport.
      maxBytes: 512 * 1024,
      maxTextChars: 8000,
      maxRedirects: 2,
      preferMainContent: true,
    );

    try {
      return await _read(stack.fetcher, link);
    } finally {
      stack.close();
    }
  }

  static bool _admitRankedDestination(Uri destination) {
    final admitted = AssistantPublicWebLink.fromSearchResult(destination.toString());
    // The stricter ranked-source policy must decide before DNS/HTTP, not just
    // suppress a private redirect target after it has already been fetched.
    // Fragments are not sent over HTTP; all other URL components must match.
    return admitted != null &&
        admitted.url.toString() == destination.toString().split('#').first;
  }

  Future<AssistantPublicWebExcerpt?> _read(
    WorkshopPublicWebPageFetcher fetcher,
    AssistantPublicWebLink link,
  ) async {
    try {
      final response = await fetcher.fetch(
        link.url.toString(),
        requireCompleteDocumentResponse: true,
        admitDestination: link.isRankedSearchResult || link.destinationPolicy != null
            ? (destination) =>
                (!link.isRankedSearchResult || _admitRankedDestination(destination)) &&
                (link.destinationPolicy?.call(destination) ?? true)
            : null,
        isRequestActive: link.requestActivity,
      );
      if (!response.isSuccess || response.page == null) return null;
      final page = response.page!;
      final text = page.text.trim();
      if (text.isEmpty) return null;
      return AssistantPublicWebExcerpt(
        host: page.url.host,
        text: text,
        sourceUrl: page.url,
      );
    } catch (_) {
      // Fetcher logs only coarse statuses, not full query URLs or page text.
      return null;
    }
  }
}
