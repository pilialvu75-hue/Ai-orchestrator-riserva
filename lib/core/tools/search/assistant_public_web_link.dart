/// A single public HTTPS page link from an approved Assistant retrieval path.
///
/// This class does not open network connections: callers must still use a
/// public-address-validated, DNS-pinned HTTP transport. It never interprets
/// links that appear only in documents, assistant replies or older context.
final class AssistantPublicWebLink {
  const AssistantPublicWebLink._(this.url, {
    this.isRankedSearchResult = false,
    this.requestActivity,
    this.destinationPolicy,
  });

  final Uri url;
  /// Ranked discovery is stricter than a URL explicitly supplied by the user.
  final bool isRankedSearchResult;
  /// Transient approval/activity lease for bounded ranked-source retrieval.
  /// Never serialized into the tool contract or sent to a destination.
  final bool Function()? requestActivity;
  /// Additional request-local constraint, enforced on every redirect before DNS.
  final bool Function(Uri)? destinationPolicy;

  AssistantPublicWebLink withDestinationPolicy(bool Function(Uri) admit) =>
      AssistantPublicWebLink._(url, isRankedSearchResult: isRankedSearchResult,
        requestActivity: requestActivity, destinationPolicy: admit);


  AssistantPublicWebLink withRequestActivity(bool Function() isActive) =>
      AssistantPublicWebLink._(url,
        isRankedSearchResult: isRankedSearchResult,
        requestActivity: isActive,
        destinationPolicy: destinationPolicy,
      );

  /// Ranked public search destinations have a separate, stricter boundary.
  /// Never fetch query-bearing URLs automatically (they may contain tracking
  /// identifiers or private tokens), credentials, ports or embedded links.
  /// The reader MUST still perform public-address checks and DNS pinning.
  static AssistantPublicWebLink? fromSearchResult(String input) {
    final raw = input.trim();
    if (raw.isEmpty || raw.length > 2048 || RegExp(r'\s').hasMatch(raw)) {
      return null;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.hasQuery) return null;
    final admitted = fromUserMessage(raw);
    if (admitted == null) return null;
    return AssistantPublicWebLink._(admitted.url, isRankedSearchResult: true);
  }

  static AssistantPublicWebLink? fromUserMessage(String input) {
    if (input.isEmpty || input.length > 4096) return null;
    final links = RegExp(r'https?://[^\s<>]+', caseSensitive: false)
        .allMatches(input)
        .toList(growable: false);
    if (links.length != 1) return null;
    final raw = links.single.group(0)!
        .replaceFirst(RegExp(r'''[)\].,;!?'"]+$'''), '');
    final parsed = Uri.tryParse(raw);
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'https' ||
        !parsed.hasAuthority ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasPort) {
      return null;
    }

    final host = parsed.host.toLowerCase();
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.home.arpa') ||
        host == 'youtube.com' ||
        host.endsWith('.youtube.com') ||
        host == 'youtu.be' ||
        host.endsWith('.youtu.be') ||
        host == 'youtube-nocookie.com' ||
        host.endsWith('.youtube-nocookie.com')) {
      // YouTube has a separate source-specific metadata path; never read a
      // YouTube watch page and mistake its boilerplate for video content.
      return null;
    }

    // Fragments identify sections on a client page, not HTTP resources.
    final normalized = Uri.parse(parsed.toString().split('#').first);
    return AssistantPublicWebLink._(normalized);
  }
}

/// Verified source extraction, not a generated summary.
final class AssistantPublicWebExcerpt {
  const AssistantPublicWebExcerpt({
    required this.host,
    required this.text,
    this.sourceUrl,
  });

  final String host;
  final String text;
  /// The final URL actually opened, after the reader's checked redirects.
  /// Optional only for existing synthetic/injected readers.
  final Uri? sourceUrl;
}

/// The implementation lives in the application layer, where the hardened
/// public Web fetch stack can be shared with Cantiere. LOCAL receives only
/// the extracted public text, never an outbound Cloud inference request.
abstract interface class AssistantPublicWebReader {
  Future<AssistantPublicWebExcerpt?> read(AssistantPublicWebLink link);
}
