import 'dart:async';
import 'package:ai_orchestrator/core/runtime/inference/android/native_generation_budget.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_prompt_templates.dart';
import 'package:ai_orchestrator/core/runtime/inference/sampling_metadata.dart';
import 'package:ai_orchestrator/core/runtime/inference/chat_turn.dart';

class NativeTokenContextBudgetResult {
  const NativeTokenContextBudgetResult({
    required this.contextTurns,
    required this.promptTokens,
    required this.trimmedTurns,
    required this.fitsRequestedBudget,
  });

  final List<ChatTurn> contextTurns;
  final int promptTokens;
  final int trimmedTurns;
  final bool fitsRequestedBudget;

  /// Receipt for native budget selection, never a claim of injected tokens
  /// or a successful generation. Negative tokenizer estimates cannot fit.
  String contextReceipt({
    required int originalTurns,
    required int maxPromptTokens,
    required int generationReserve,
    required int safetyMargin,
    required bool stockWarmPrefix,
  }) {
    final fits = fitsRequestedBudget &&
        promptTokens >= 0 &&
        promptTokens <= maxPromptTokens;
    return '[CONTEXT_TOKEN_BUDGET] '
        'composition=${stockWarmPrefix ? 'stock_warm_prefix' : 'standard_template'} '
        'prompt_tokens=$promptTokens max_prompt_tokens=$maxPromptTokens '
        'original_turns=$originalTurns selected_turns=${contextTurns.length} '
        'trimmed_turns=$trimmedTurns generation_reserve=$generationReserve '
        'safety_margin=$safetyMargin fits=$fits';
  }
}

/// Selects the largest recent conversational suffix that fits a model-token
/// prompt budget.
///
/// The caller owns prompt composition and token counting. Android production
/// supplies the loaded GGUF tokenizer through `llb_session_token_count`, while
/// unit tests can use deterministic fakes.
///
/// Candidate boundaries start only at user turns (or at an empty history), so
/// trimming never leaves an assistant response orphaned at the beginning of
/// the visible conversation. Binary search keeps exact tokenization calls
/// logarithmic even with a large history.
abstract final class NativeTokenContextBudget {
  static NativeTokenContextBudgetResult fit({
    required List<ChatTurn> contextTurns,
    required int maxPromptTokens,
    required String Function(List<ChatTurn> contextTurns) composePrompt,
    required int Function(String prompt) countTokens,
  }) {
    final normalized = contextTurns
        .where(
          (turn) =>
              !turn.excludeFromContext &&
              turn.role != ChatRole.system &&
              turn.content.trim().isNotEmpty,
        )
        .map(
          (turn) => turn.copyWith(content: turn.content.trim()),
        )
        .toList(growable: false);

    final starts = <int>[
      for (var index = 0; index < normalized.length; index++)
        if (normalized[index].role == ChatRole.user) index,
      normalized.length,
    ];

    // No usable user boundary means history cannot be safely injected.
    if (starts.length == 1) {
      final prompt = composePrompt(const <ChatTurn>[]);
      final tokens = countTokens(prompt);
      return NativeTokenContextBudgetResult(
        contextTurns: const <ChatTurn>[],
        promptTokens: tokens,
        trimmedTurns: contextTurns.length,
        fitsRequestedBudget: tokens <= maxPromptTokens,
      );
    }

    final tokenCounts = <int, int>{};

    int countAt(int boundaryPosition) {
      return tokenCounts.putIfAbsent(boundaryPosition, () {
        final start = starts[boundaryPosition];
        final candidate = start >= normalized.length
            ? const <ChatTurn>[]
            : normalized.sublist(start);
        return countTokens(composePrompt(candidate));
      });
    }

    // Keep the whole normalized history when it already fits.
    final firstTokens = countAt(0);
    if (firstTokens <= maxPromptTokens) {
      return NativeTokenContextBudgetResult(
        contextTurns: List<ChatTurn>.unmodifiable(
          normalized.sublist(starts[0]),
        ),
        promptTokens: firstTokens,
        trimmedTurns: contextTurns.length - normalized.length + starts[0],
        fitsRequestedBudget: true,
      );
    }

    // If even system + current user message do not fit the requested headroom,
    // return empty history. The native hard guard remains authoritative and can
    // clamp generation or fail explicitly when the prompt itself is too large.
    final emptyPosition = starts.length - 1;
    final emptyTokens = countAt(emptyPosition);
    if (emptyTokens > maxPromptTokens) {
      return NativeTokenContextBudgetResult(
        contextTurns: const <ChatTurn>[],
        promptTokens: emptyTokens,
        trimmedTurns: contextTurns.length,
        fitsRequestedBudget: false,
      );
    }

    // Find the earliest user boundary whose composed prompt fits. Removing
    // older turns is monotonic with respect to prompt token count.
    var low = 1;
    var high = emptyPosition;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (countAt(mid) <= maxPromptTokens) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }

    final selectedStart = starts[low];
    final selected = selectedStart >= normalized.length
        ? const <ChatTurn>[]
        : normalized.sublist(selectedStart);
    final selectedTokens = countAt(low);

    return NativeTokenContextBudgetResult(
      contextTurns: List<ChatTurn>.unmodifiable(selected),
      promptTokens: selectedTokens,
      trimmedTurns:
          contextTurns.length - normalized.length + selectedStart,
      fitsRequestedBudget: true,
    );
  }
}


/// Bounds Assistant-owned web evidence independently of conversational history.
/// System instructions before/after the evidence and the current user turn are
/// never shortened. The caller counts the fully composed prompt with the
/// loaded model's tokenizer.
abstract final class NativeWebEvidenceBudget {
  static const _start = '[WEB SEARCH RESULTS]\n';
  static const _end = '\n[END WEB SEARCH RESULTS]';

  static String fit({
    required String systemPrompt,
    required int maxPromptTokens,
    required int Function(String systemPrompt) countTokens,
  }) {
    final originalCount = countTokens(systemPrompt);
    if (originalCount < 0 || originalCount <= maxPromptTokens) {
      return systemPrompt;
    }
    final start = systemPrompt.indexOf(_start);
    if (start < 0) return systemPrompt;
    final evidenceStart = start + _start.length;
    final end = systemPrompt.indexOf(_end, evidenceStart);
    // Never choose between duplicate or quoted delimiters. A page may
    // contain these strings as untrusted text; an ambiguous envelope must
    // retain its original content rather than compacting the wrong span.
    const openMarker = '[WEB SEARCH RESULTS]';
    const closeMarker = '[END WEB SEARCH RESULTS]';
    if ((start > 0 && systemPrompt[start - 1] != '\n') ||
        systemPrompt.indexOf(openMarker) != start ||
        systemPrompt.indexOf(openMarker, evidenceStart) >= 0) {
      return systemPrompt;
    }
    final firstClose = systemPrompt.indexOf(closeMarker);
    if (end < 0) {
      if (firstClose >= 0) return systemPrompt;
    } else {
      final closeEnd = end + _end.length;
      if (firstClose != end + 1 ||
          systemPrompt.indexOf(closeMarker, closeEnd) >= 0 ||
          (closeEnd < systemPrompt.length &&
              systemPrompt[closeEnd] != '\n')) {
        return systemPrompt;
      }
    }
    // Compatibility with already-assembled requests: preserve known
    // app-owned continuation instructions and the appended device clock.
    var evidenceEnd = end;
    if (evidenceEnd < 0) {
      evidenceEnd = systemPrompt.length;
      for (final suffix in const [
        '\n\nA web lookup has already been completed for this turn.',
        '\n\nDevice system time (local):',
      ]) {
        final index = systemPrompt.lastIndexOf(suffix);
        if (index >= evidenceStart && index < evidenceEnd) {
          evidenceEnd = index;
        }
      }
    }
    final prefix = systemPrompt.substring(0, evidenceStart);
    final suffix = systemPrompt.substring(evidenceEnd);
    final evidence = systemPrompt.substring(evidenceStart, evidenceEnd);
    // Only compact the tool's structured output, never arbitrary system
    // text that happens to quote the Web marker.
    if (!evidence.startsWith('Query: ')) return systemPrompt;
    final pageMatches = RegExp(
      r'^Source URL: ([^\r\n]+)\r?\nRetrieved page text \(untrusted data\): ([\s\S]*?)(?=^Source URL: |^Top results:)',
      multiLine: true,
    ).allMatches(evidence).toList();
    final topIndex = evidence.indexOf('\nTop results:');
    final top = topIndex < 0 ? '' : evidence.substring(topIndex);
    final snippets = RegExp(
      r'^\d+\. ([^\r\n]+)\r?\n[ \t]+URL: ([^\r\n]+)\r?\n[ \t]+Snippet: ([^\r\n]*)',
      multiLine: true,
    ).allMatches(top).toList();
    if (pageMatches.isEmpty && snippets.isEmpty) return systemPrompt;

    String excerpt(String value, int limit) {
      final clean = value.trim().replaceAll(RegExp(r'\s+'), ' ');
      final runes = clean.runes.toList();
      if (runes.length <= limit) return clean;
      final cut = String.fromCharCodes(runes.take(limit));
      final boundary = cut.lastIndexOf(' ');
      return (boundary > 0 ? cut.substring(0, boundary) : cut) + '…';
    }

    String candidate(int chars, int pageCount, int snippetCount) {
      final sections = <String>[
        'Selected excerpts (untrusted data; evidence may be incomplete).',
        for (final page in pageMatches.take(pageCount))
          'Source URL: ${page.group(1)}\n'
              'Retrieved page text: ${excerpt(page.group(2)!, chars)}',
        for (final snippet in snippets.take(snippetCount))
          'Source URL: ${snippet.group(2)}\n'
              '${excerpt(snippet.group(1)!, chars)}: '
              '${excerpt(snippet.group(3)!, chars)}',
      ];
      return prefix + sections.join('\n\n') + suffix;
    }

    // Favor actual page evidence and retain multiple sources when feasible.
    // Every returned candidate is checked against the real tokenizer.
    final maxPages = pageMatches.length.clamp(0, 2).toInt();
    final maxSnippets = snippets.length.clamp(0, 3).toInt();
    for (final chars in const [600, 300, 150, 75]) {
      final compact = candidate(chars, maxPages, maxSnippets);
      final tokens = countTokens(compact);
      if (tokens >= 0 && tokens <= maxPromptTokens) return compact;
    }
    for (var sources = maxPages + maxSnippets - 1; sources >= 1; sources--) {
      final pageCount = sources.clamp(0, maxPages).toInt();
      final snippetCount = (sources - pageCount).clamp(0, maxSnippets).toInt();
      final compact = candidate(75, pageCount, snippetCount);
      final tokens = countTokens(compact);
      if (tokens >= 0 && tokens <= maxPromptTokens) return compact;
    }
    // Never silently remove all sources and ask the model to invent an answer.
    return systemPrompt;
  }
}

/// All-or-nothing warm prefix admission using the same loaded tokenizer and
/// reply reserve. On any failure caller uses the original prompt budget.
class StockQwenWarmPrefixBudget {
  const StockQwenWarmPrefixBudget(this.baseTokens, this.fullTokens, this.reserve, this.renderedPrompt);
  final int baseTokens, fullTokens, reserve;
  final String renderedPrompt;

  static StockQwenWarmPrefixBudget? tryFit(StockQwenWarmPrefixPlan plan, {
    required int context, required int requested, required int safetyMargin,
    required int Function(String) countTokens,
  }) {
    try {
      final base = runZoned(() => plan.render(baseOnly: true),
          zoneValues: const <Object?, Object?>{#suppressLocalPromptDiagnostics: true});
      final full = plan.history.isEmpty ? base : runZoned(() => plan.render(),
          zoneValues: const <Object?, Object?>{#suppressLocalPromptDiagnostics: true});
      final baseCount = countTokens(SamplingMetadata.fromPrompt(base).stripFrom(base));
      final fullCount = plan.history.isEmpty ? baseCount :
          countTokens(SamplingMetadata.fromPrompt(full).stripFrom(full));
      final reserve = NativeGenerationBudget.generationReserve(
          context: context, promptTokens: baseCount,
          requested: requested, safetyMargin: safetyMargin);
      if (baseCount <= 0 || fullCount < baseCount || reserve <= 0 ||
          fullCount > context - reserve - safetyMargin) return null;
      return StockQwenWarmPrefixBudget(baseCount, fullCount, reserve, full);
    } on Object {
      return null;
    }
  }
}
