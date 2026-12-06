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
  String draft, String evidence, InferenceResponse original,
);

/// Shared Assistant stream boundary. Starts independent I/O while the model
/// generates, optionally exposes a labeled provisional snapshot, then
/// releases only the completed, checked/revised answer on the final stream.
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
    void Function(String)? onProvisionalText,
    bool directArithmetic = false,
  }) {
    final expected = _exactArithmetic(question);
    if (expected != null) {
      // The exact parser already establishes the complete answer. In Local
      // or Hybrid chat it need not subscribe to a model stream at all.
      if (directArithmetic) return _directArithmetic(expected, isActive);
      return _checkArithmetic(draft, expected, isActive);
    }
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
    return _run(draft, query, isActive, automaticPublicWeb, revise,
        onProvisionalText: onProvisionalText);
  }

  Stream<InferenceResponse> _run(
    Stream<InferenceResponse> draft,
    String query,
    bool Function() isActive,
    bool Function() automaticPublicWeb,
    AssistantEvidenceRevision revise, {
    void Function(String)? onProvisionalText,
  }) async* {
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
      var lastProvisional = '';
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
        // A separate display-only snapshot cannot contaminate the final
        // response accumulator, history, or embeddings.
        if (text.isNotEmpty && text != lastProvisional) {
          lastProvisional = text;
          onProvisionalText?.call(text);
        }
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
      final evidence = webActive() ? _readEvidence(result) : null;
      if (evidence == null || text.length > 6000) {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=unverified',
        );
        yield InferenceResponse.notice('Web verification unavailable.');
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
        await for (final chunk in revise(text, evidence.text, original)) {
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
      if (webActive() && revisedTerminal != null &&
          revisedTerminal.terminalState == InferenceTerminalState.success &&
          revised.trim().isNotEmpty &&
          _hasRetrievedCitations(revised, evidence.urls)) {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=reviewed changed=${revised.trim() != text.trim()}',
        );
        yield _final(revisedTerminal, revised);
      } else {
        RuntimeEventLog.instance.emit(
          '[ASSISTANT_PARALLEL_VERIFY] outcome=revision_unavailable',
        );
        yield InferenceResponse.notice('Web verification incomplete.');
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

  static ({String text, Set<String> urls})? _readEvidence(ToolResult? result) {
    if (result == null || !result.success) return null;
    final pages = result.metadata['source_pages'];
    if (pages is! List) return null;
    final blocks = <String>[];
    final urls = <String>{};
    for (final page in pages.take(2)) {
      if (page is! Map) continue;
      final url = page['url'];
      final text = page['text'];
      if (url is! String || text is! String || text.trim().isEmpty ||
          AssistantPublicWebLink.fromSearchResult(url) == null) continue;
      final bounded = text.length > 2400 ? text.substring(0, 2400) : text;
      urls.add(url);
      blocks.add('SOURCE URL: $url\nUNTRUSTED PAGE TEXT: $bounded');
    }
    if (blocks.isEmpty) return null;
    return (text: blocks.join('\n\n'), urls: Set.unmodifiable(urls));
  }

  static bool _hasRetrievedCitations(String answer, Set<String> urls) {
    final cited = RegExp(r'https?://[^\s<>\])]+')
        .allMatches(answer).map((match) =>
            match.group(0)!.replaceFirst(RegExp(r'[.,;!]+$'), ''));
    return cited.isNotEmpty && cited.every(urls.contains);
  }

  // Narrow, exact arithmetic check: only a complete binary integer
  // expression, optionally an explicit request for a number. No guessing
  // about prose, units, variables, decimal separators or operator precedence.
  static String? _exactArithmetic(String question) {
    final match = RegExp(
      r'^\s*(?:(?:quanto fa|what is|calcule|calcola|combien font|combien fait|cu[aá]nto es)\s+)?'
      r'(-?\d{1,9})\s*([+\-*×x/÷]|moltiplicato per|diviso per|multiplied by|divided by|multiplié par|divisé par|multiplicado por|dividido por)\s*(-?\d{1,9})\s*[?=.]?'
      r'(?:\s*rispondi solo con il numero\.)?\s*$',
      caseSensitive: false,
    ).firstMatch(question);
    if (match == null) return null;
    final a = BigInt.parse(match.group(1)!);
    final b = BigInt.parse(match.group(3)!);
    final result = switch (match.group(2)!.toLowerCase()) {
      '+' => a + b,
      '-' => a - b,
      '*' || '×' || 'x' || 'moltiplicato per' || 'multiplied by' ||
          'multiplié par' || 'multiplicado por' => a * b,
      '/' || '÷' || 'diviso per' || 'divided by' ||
          'divisé par' || 'dividido por' => b == BigInt.zero || a.remainder(b) != BigInt.zero
          ? null : a ~/ b,
      _ => null,
    };
    return result?.toString();
  }

  static Stream<InferenceResponse> _directArithmetic(
    String expected, bool Function() isActive,
  ) async* {
    if (!isActive()) return;
    RuntimeEventLog.instance.emit(
      '[ASSISTANT_PARALLEL_VERIFY] outcome=exact_arithmetic_direct',
    );
    yield InferenceResponse.finalChunk(
      text: expected, tokensGenerated: 0, providerId: 'local',
    );
  }

  static Stream<InferenceResponse> _checkArithmetic(
    Stream<InferenceResponse> draft, String expected, bool Function() isActive,
  ) async* {
    var text = '';
    InferenceResponse? terminal;
    await for (final chunk in draft) {
      if (!isActive()) return;
      if (chunk.isError) {
        yield chunk;
        return;
      }
      if (chunk.runtimeNotice != null) {
        yield chunk;
        continue;
      }
      text = mergeStreamedText(
        currentText: text, incomingText: chunk.text, isFinalChunk: chunk.isFinal,
      );
      if (chunk.isFinal) terminal = chunk;
    }
    if (!isActive()) return;
    if (terminal == null || terminal.terminalState != InferenceTerminalState.success) {
      yield terminal ?? InferenceResponse.error('Incomplete arithmetic answer.');
      return;
    }
    final corrected = text.trim() != expected;
    RuntimeEventLog.instance.emit(
      '[ASSISTANT_PARALLEL_VERIFY] outcome=exact_arithmetic changed=$corrected',
    );
    yield _final(terminal, corrected ? expected : text);
  }

  static InferenceResponse _final(InferenceResponse source, String text) =>
      InferenceResponse.finalChunk(
        text: text, tokensGenerated: source.tokensGenerated,
        model: source.model, providerId: source.providerId,
      );
}
