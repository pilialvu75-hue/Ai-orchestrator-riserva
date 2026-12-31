import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';

/// A source-only fallback, not an answer synthesized by an LLM.
/// Only page excerpts actually returned by the hardened reader are used.
/// Search snippets and arbitrary prompt markers are not evidence.
abstract final class AssistantWebSourceFallback {
  /// A successful search discovery or a page count alone is not proof
  /// that the application actually opened a public source.
  static bool hasOpenedPublicSource(ToolResult result) {
    final raw = result.metadata['source_pages'];
    if (!result.success || raw is! List) return false;
    return raw.any((page) {
      if (page is! Map) return false;
      final url = page['url'];
      final text = page['text'];
      return url is String && text is String && text.trim().isNotEmpty &&
          AssistantPublicWebLink.fromSearchResult(url) != null;
    });
  }

  static const discoveryOnlyInstruction =
      'Discovery results only: no public source page was opened. '
      'Do not claim to have visited a page or verified a factual claim. '
      'You may provide search leads explicitly labeled as unverified.';

  /// Unconsulted public links are only search leads, never citations or
  /// evidence. Do not copy snippets or result titles into the answer.
  static String? renderDiscoveryLeads(String question, ToolResult result) {
    final raw = result.metadata['results'];
    if (!result.success || hasOpenedPublicSource(result) || raw is! List) {
      return null;
    }
    final links = <String>{};
    for (final item in raw) {
      if (item is! Map || item['url'] is! String) continue;
      final link = AssistantPublicWebLink.fromSearchResult(item['url'] as String);
      if (link == null) continue;
      links.add(link.url.toString());
      if (links.length == 3) break;
    }
    if (links.isEmpty) return null;
    final label = switch (_language(question)) {
      'it' => 'Collegamenti candidati non verificati: nessuna pagina fonte è stata aperta.',
      'fr' => 'Liens candidats non vérifiés : aucune page source n’a été ouverte.',
      'es' => 'Enlaces candidatos sin verificar: no se abrió ninguna página fuente.',
      _ => 'Unverified candidate links: no source page was opened.',
    };
    return '$label\n\n${links.join('\n\n')}';
  }

  static String? render(String question, ToolResult result) {
    final raw = result.metadata['source_pages'];
    if (!result.success || raw is! List) return null;
    final blocks = <String>[];
    final seen = <String>{};
    for (final page in raw) {
      if (page is! Map) continue;
      final url = page['url'];
      final text = page['text'];
      if (url is! String || text is! String) continue;
      final link = AssistantPublicWebLink.fromSearchResult(url);
      if (link == null || text.trim().isEmpty ||
          !seen.add(link.url.toString())) {
        continue;
      }
      final plain = text.trim().replaceAll(RegExp(r'[\r\n\t]+'), ' ')
          .replaceAll(RegExp(r'[<>\[\]\x60]'), ' ');
      final excerpt = plain.length > 1000 ? '${plain.substring(0, 1000)}…' : plain;
      blocks.add('> $excerpt\n\n${link.url}');
      if (blocks.length == 2) break;
    }
    if (blocks.isEmpty) return null;
    final language = _language(question);
    final italian = language == 'it';
    final french = language == 'fr';
    final spanish = language == 'es';
    final intro = italian
        ? 'Il modello locale non è disponibile. Ecco gli estratti realmente recuperati dalle fonti pubbliche. Non sono una risposta verificata o una sintesi.'
        : french
            ? 'Le modèle local est indisponible. Voici les extraits réellement récupérés des sources publiques. Ce ne sont ni une réponse vérifiée ni une synthèse.'
            : spanish
                ? 'El modelo local no está disponible. Estos son extractos recuperados de fuentes públicas, no una respuesta verificada ni un resumen.'
                : 'The local model is unavailable. These are retrieved public source excerpts, not a verified answer or a synthesis.';
    return '$intro\n\n${blocks.join('\n\n')}';
  }
  static String _language(String question) {
    final value = question.toLowerCase();
    final italian = RegExp(r'\b(?:chi|cosa|quale|quali|quanto|come|cerca|oggi|domani|stasera|notizie|perch[eé])\b').hasMatch(value);
    final french = RegExp(r'\b(?:qui|quel|quelle|quels|quelles|cherche|combien|comment|demain|ce soir|pourquoi)\b').hasMatch(value);
    final spanish = RegExp(r'\b(?:qu[eé]|qui[eé]n|cu[aá]l|cu[aá]nto|busca|ma[ñn]ana|c[oó]mo)\b').hasMatch(value);
    return italian ? 'it' : french ? 'fr' : spanish ? 'es' : 'en';
  }
}
