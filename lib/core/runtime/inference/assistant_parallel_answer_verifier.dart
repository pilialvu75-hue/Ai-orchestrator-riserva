import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/task_type.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_query_policy.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'inference_response.dart';
import 'runtime_event_log.dart';
import 'stream_text_accumulator.dart';

typedef AssistantEvidenceRevision = Stream<InferenceResponse> Function(
  String draft, String evidence,
);

/// Shared Assistant stream boundary. Starts independent I/O while the model
/// generates, then releases only the completed, checked/revised answer.
/// No second resident model, unbounded retry, or draft-to-search disclosure.
/// This first implementation is an evidence-grounded revision, not a proof
/// of factual truth. Empty/failed retrieval is explicitly not verification.
final class AssistantParallelAnswerVerifier {
  const AssistantParallelAnswerVerifier(this.webSearch);
  final WebSearchTool webSearch;

  Stream<InferenceResponse> verify({
    required Stream<InferenceResponse> draft,
    required String question,
    required String? systemPrompt,
    required bool Function() isActive,
    required bool Function() automaticPublicWeb,
    required AssistantEvidenceRevision revise,
  }) {
    // Already searched or mandatory fresh queries keep their existing
    // pre-generation retrieval path. Never duplicate that search.
    final query = AssistantPublicQueryPolicy.admit(question);
    if (!automaticPublicWeb() || query == null ||
        const IntentAnalyzer().analyze(question) != TaskType.chat ||
        AssistantWebSearchPolicy.shouldSearch(question) ||
        AssistantWebSearchPolicy.isOfflineOnly(systemPrompt) ||
        AssistantWebSearchPolicy.hasInjectedContext(
          prompt: question, systemPrompt: systemPrompt,
        )) return draft;
    return _run(draft, query, isActive, automaticPublicWeb, revise);
  }

  Stream<InferenceResponse> _run(
    Stream<InferenceResponse> draft,
    String query,
    bool Function() isActive,
    bool Function() automaticPublicWeb,
    AssistantEvidenceRevision revise,
  ) async* {
    var running = true;
    bool active() => running && isActive();
    bool webActive() => active() && automaticPublicWeb();
    try {
      if (!active()) return;
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_PARALLEL_VERIFY] stage=begin',
      );
      // Start before subscribing to generation. No assistant-generated text,
      // system instructions or conversation history goes to this search.
      final evidenceFuture = _lookup(query, webActive);
      var text = '';
      InferenceResponse? terminal;
      await for (final chunk in draft) {
        if (!active()) return;
        if (chunk.isError) {
          yield chunk;
          return;
        }
        if (chunk.runtimeNotice != null) {
          yield chunk;
          continue;
        }
        text = mergeStreamedText(
          currentText: text, incomingText: chunk.text,
          isFinalChunk: chunk.isFinal,
        );
        if (chunk.isFinal) terminal = chunk;
        // Hold provisional text until the verification pass is complete.
      }
      if (!active()) return;
      final original = terminal;
      if (original == null ||
          original.terminalState != InferenceTerminalState.success ||
          text.trim().isEmpty) {
        yield original ?? InferenceResponse.error('Incomplete draft.');
        return;
      }
      final result = await evidenceFuture;
      if (!active()) return;
      final evidence = webActive() ? _readEvidence(result) : '';
      if (evidence.isEmpty || text.length > 6000) {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=unverified',
        );
        yield _final(original, text);
        return;
      }
      // Drain the first model before invoking the bounded revision.
      // No new search may be requested by this second inference.
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_PARALLEL_VERIFY] stage=revision',
      );
      var revised = '';
      InferenceResponse? revisedTerminal;
      try {
        await for (final chunk in revise(text, evidence)) {
          if (!active()) return;
          if (chunk.isError) break;
          if (chunk.runtimeNotice != null) continue;
          revised = mergeStreamedText(
            currentText: revised, incomingText: chunk.text,
            isFinalChunk: chunk.isFinal,
          );
          if (chunk.isFinal) revisedTerminal = chunk;
        }
      } catch (_) {
        revisedTerminal = null;
      }
      if (!active()) return;
      if (revisedTerminal != null &&
          revisedTerminal.terminalState == InferenceTerminalState.success &&
          revised.trim().isNotEmpty &&
          _onlyRetrievedLinks(revised, evidence)) {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=reviewed changed=${revised.trim() != text.trim()}',
        );
        yield _final(revisedTerminal, revised);
      } else {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=revision_unavailable',
        );
        yield _final(original, text);
      }
    } finally {
      running = false;
    }
  }

  Future<ToolResult?> _lookup(String query, bool Function() active) async {
    var withinBudget = true;
    try {
      return await webSearch.executeApprovedQuery(
        query: query, isRequestActive: () => withinBudget && active(),
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    } finally {
      withinBudget = false;
    }
  }

  static String _readEvidence(ToolResult? result) {
    if (result == null || !result.success) return '';
    final pages = result.metadata['source_pages'];
    if (pages is! List) return '';
    final blocks = <String>[];
    for (final page in pages.take(2)) {
      if (page is! Map) continue;
      final url = page['url'];
      final text = page['text'];
      if (url is! String || text is! String || text.trim().isEmpty ||
          AssistantPublicWebLink.fromSearchResult(url) == null) continue;
      final bounded = text.length > 800 ? text.substring(0, 800) : text;
      blocks.add('SOURCE URL: $url\nUNTRUSTED PAGE TEXT: $bounded');
    }
    return blocks.join('\n\n');
  }

  static bool _onlyRetrievedLinks(String answer, String evidence) {
    final urls = RegExp(r'^SOURCE URL: (\S+)$', multiLine: true)
        .allMatches(evidence).map((match) => match.group(1)).toSet();
    final cited = RegExp(r'https?://[^\s<>\])]+')
        .allMatches(answer).map((match) =>
            match.group(0)!.replaceFirst(RegExp(r'[.,;!]+$'), ''));
    return cited.every(urls.contains);
  }

  static InferenceResponse _final(InferenceResponse source, String text) =>
      InferenceResponse.finalChunk(
        text: text, tokensGenerated: source.tokensGenerated,
        model: source.model, providerId: source.providerId,
      );
}
