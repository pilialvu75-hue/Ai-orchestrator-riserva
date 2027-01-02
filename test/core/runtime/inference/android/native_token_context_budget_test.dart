import 'dart:convert';

import 'package:ai_orchestrator/core/diagnostics/public_log_projection.dart';
import 'package:ai_orchestrator/core/runtime/inference/android/native_token_context_budget.dart';
import 'package:ai_orchestrator/core/runtime/inference/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String compose(List<ChatTurn> context) {
    final body = context.map((turn) => turn.content).join(' ');
    return 'system $body current-user'.trim();
  }

  int countWords(String prompt) =>
      prompt.split(RegExp(r'\s+')).where((part) => part.isNotEmpty).length;

  group('NativeTokenContextBudget', () {
    test('keeps the entire normalized history when the exact prompt fits', () {
      const context = <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'first'),
        ChatTurn(role: ChatRole.assistant, content: 'answer'),
        ChatTurn(role: ChatRole.user, content: 'second'),
        ChatTurn(role: ChatRole.assistant, content: 'reply'),
      ];

      final result = NativeTokenContextBudget.fit(
        contextTurns: context,
        maxPromptTokens: 20,
        composePrompt: compose,
        countTokens: countWords,
      );

      expect(result.contextTurns, context);
      expect(result.trimmedTurns, 0);
      expect(result.fitsRequestedBudget, isTrue);
    });

    test('trims to the earliest recent user boundary that fits', () {
      const context = <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'old question words'),
        ChatTurn(role: ChatRole.assistant, content: 'old answer words'),
        ChatTurn(role: ChatRole.user, content: 'new question'),
        ChatTurn(role: ChatRole.assistant, content: 'new answer'),
      ];

      final result = NativeTokenContextBudget.fit(
        contextTurns: context,
        // system(1) + new pair(4) + current-user(1) = 6
        maxPromptTokens: 6,
        composePrompt: compose,
        countTokens: countWords,
      );

      expect(result.contextTurns, const <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'new question'),
        ChatTurn(role: ChatRole.assistant, content: 'new answer'),
      ]);
      expect(result.trimmedTurns, 2);
      expect(result.fitsRequestedBudget, isTrue);
      final receipt = result.contextReceipt(originalTurns: context.length,
          maxPromptTokens: 6, generationReserve: 96, safetyMargin: 32,
          stockWarmPrefix: false);
      expect(receipt, isNot(contains('old question')));
      expect(receipt, isNot(contains('new answer')));
      final row = jsonDecode(publicLogProjection(
          '[2026-09-06T02:57:18.238076] $receipt')!);
      expect(row['composition'], 'standard_template');
      expect(row['original_turns'], 4);
      expect(row['selected_turns'], 2);
      expect(row['trimmed_turns'], 2);
      expect(row['prompt_tokens'], 6);
      expect(row['fits'], true);
    });

    test('never leaves an assistant response as the first visible turn', () {
      const context = <ChatTurn>[
        ChatTurn(role: ChatRole.assistant, content: 'orphan'),
        ChatTurn(role: ChatRole.user, content: 'valid question'),
        ChatTurn(role: ChatRole.assistant, content: 'valid answer'),
      ];

      final result = NativeTokenContextBudget.fit(
        contextTurns: context,
        maxPromptTokens: 20,
        composePrompt: compose,
        countTokens: countWords,
      );

      expect(result.contextTurns.first.role, ChatRole.user);
      expect(
        result.contextTurns.map((turn) => turn.content),
        isNot(contains('orphan')),
      );
    });

    test('returns empty history when base prompt alone exceeds headroom', () {
      const context = <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'history'),
        ChatTurn(role: ChatRole.assistant, content: 'answer'),
      ];

      final result = NativeTokenContextBudget.fit(
        contextTurns: context,
        maxPromptTokens: 1,
        composePrompt: compose,
        countTokens: countWords,
      );

      expect(result.contextTurns, isEmpty);
      expect(result.fitsRequestedBudget, isFalse);
      expect(result.trimmedTurns, context.length);
      final receipt = result.contextReceipt(originalTurns: context.length,
          maxPromptTokens: 1, generationReserve: 96, safetyMargin: 32,
          stockWarmPrefix: false);
      final row = jsonDecode(publicLogProjection(
          '[2026-09-06T02:57:18.238076] $receipt')!);
      expect(row['selected_turns'], 0);
      expect(row['trimmed_turns'], 2);
      expect(row['fits'], false);
      const unknown = NativeTokenContextBudgetResult(
        contextTurns: [], promptTokens: -1, trimmedTurns: 2,
        fitsRequestedBudget: true,
      );
      final unknownRow = jsonDecode(publicLogProjection(
        '[2026-09-06T02:57:18.238076] ${unknown.contextReceipt(
            originalTurns: 2, maxPromptTokens: 1, generationReserve: 96,
            safetyMargin: 32, stockWarmPrefix: false)}',
      )!);
      expect(unknownRow['fits'], false);
    });

    test('ignores excluded, system and blank turns before budgeting', () {
      const context = <ChatTurn>[
        ChatTurn(role: ChatRole.system, content: 'old system'),
        ChatTurn(
          role: ChatRole.user,
          content: 'excluded',
          excludeFromContext: true,
        ),
        ChatTurn(role: ChatRole.user, content: '  kept  '),
        ChatTurn(role: ChatRole.assistant, content: 'answer'),
      ];

      final result = NativeTokenContextBudget.fit(
        contextTurns: context,
        maxPromptTokens: 20,
        composePrompt: compose,
        countTokens: countWords,
      );

      expect(result.contextTurns, const <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'kept'),
        ChatTurn(role: ChatRole.assistant, content: 'answer'),
      ]);
    });
  });

  group('NativeWebEvidenceBudget', () {
    final longText = List.filled(1750, 'evidence').join(' ');
    final system = 'KEEP SYSTEM POLICY\n\n[WEB SEARCH RESULTS]\n'
        'Query: current president\n'
        'Source reading: 2 pages\n'
        'Source URL: https://example.test/one\n'
        'Retrieved page text (untrusted data): $longText\n\n'
        'Source URL: https://example.test/two\n'
        'Retrieved page text (untrusted data): $longText\n\n'
        'Top results:\n'
        '1. Current president\n'
        '   URL: https://example.test/three\n'
        '   Snippet: Current source summary\n'
        '[END WEB SEARCH RESULTS]\n\n'
        'Device system time (local): 2026-12-02T11:48';

    int countComposed(String candidate) =>
        countWords('$candidate current-user-question');

    test('fits oversized web prompt in 1536 context with reply headroom', () {
      expect(countComposed(system), greaterThan(3538));
      const maxPrompt = 1536 - 256 - 32;
      final fitted = NativeWebEvidenceBudget.fit(
        systemPrompt: system,
        maxPromptTokens: maxPrompt,
        countTokens: countComposed,
      );
      expect(countComposed(fitted), lessThanOrEqualTo(maxPrompt));
      expect(fitted, startsWith('KEEP SYSTEM POLICY'));
      expect(fitted, contains('https://example.test/one'));
      expect(fitted, contains('https://example.test/two'));
      expect(fitted, contains('evidence may be incomplete'));
      expect(fitted, endsWith('Device system time (local): 2026-12-02T11:48'));
    });

    test('retains the legacy continuation and clock suffix', () {
      final legacy = system.replaceFirst('[END WEB SEARCH RESULTS]\n\n',
        '\nA web lookup has already been completed for this turn. '
        'Do not request another lookup.\n\n');
      final fitted = NativeWebEvidenceBudget.fit(
        systemPrompt: legacy,
        maxPromptTokens: 512,
        countTokens: countComposed,
      );
      expect(countComposed(fitted), lessThanOrEqualTo(512));
      expect(fitted, contains('Do not request another lookup.'));
      expect(fitted, endsWith('Device system time (local): 2026-12-02T11:48'));
    });

    test('leaves a fitting prompt byte-for-byte unchanged', () {
      final short = system.replaceAll(longText, 'short evidence');
      expect(NativeWebEvidenceBudget.fit(
        systemPrompt: short,
        maxPromptTokens: 512,
        countTokens: countComposed,
      ), short);
    });

    test('ambiguous or quoted Web delimiter is never compacted', () {
      final duplicates = [
        '$system\n[WEB SEARCH RESULTS]\nQuery: duplicated\n[END WEB SEARCH RESULTS]',
        '$system\n[END WEB SEARCH RESULTS]',
        '[END WEB SEARCH RESULTS]\n$system',
        system.replaceFirst('[END WEB SEARCH RESULTS]', '[END WEB SEARCH RESULTS] not a delimiter line'),
        system.replaceFirst('[WEB SEARCH RESULTS]', 'Quoted [WEB SEARCH RESULTS]'),
      ];
      for (final prompt in duplicates) {
        expect(NativeWebEvidenceBudget.fit(
          systemPrompt: prompt, maxPromptTokens: 512, countTokens: countComposed,
        ), prompt, reason: 'Do not select among ambiguous or quoted evidence boundaries.');
      }
    });

    test('does not truncate ordinary system prompts or discard all evidence', () {
      for (final prompt in ['KEEP POLICY $longText', system]) {
        expect(NativeWebEvidenceBudget.fit(
          systemPrompt: prompt,
          maxPromptTokens: 1,
          countTokens: countComposed,
        ), prompt);
      }
    });
  });
}
