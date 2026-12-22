import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/core/runtime/inference/assistant_web_continuation_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';

class _ScriptedDelegate extends LocalRuntimeProvider {
  _ScriptedDelegate(this.script);

  final Stream<InferenceResponse> Function() script;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    return script();
  }
}

InferenceRequest _request({
  String prompt = 'Quanto fa 17 x 24?',
  String modelId = 'qwen3_4b',
}) {
  return InferenceRequest(
    sessionId: 'assistant-qwen-cleanup',
    prompt: prompt,
    modelId: modelId,
    modelPath: '/models/qwen3-4b.gguf',
    maxTokens: 64,
  );
}

Stream<InferenceResponse> _rawResponses(
  String raw, {
  List<String>? tokenParts,
  bool includeFinal = true,
}) async* {
  for (final part in tokenParts ?? <String>[raw]) {
    if (part.isEmpty) continue;
    yield InferenceResponse.token(text: part, model: 'qwen3_4b');
  }
  if (includeFinal) {
    yield InferenceResponse.finalChunk(
      text: raw,
      tokensGenerated: 12,
      model: 'qwen3_4b',
    );
  }
}

void main() {
  test('Qwen leading think block never reaches Assistant tokens or final',
      () async {
    const raw = '<think>\n\nprivate plan\n\n</think>\n\n17 x 24 = 408';
    const expected = '17 x 24 = 408';

    for (var split = 0; split <= raw.length; split++) {
      final delegate = _ScriptedDelegate(
        () => _rawResponses(
          raw,
          tokenParts: [raw.substring(0, split), raw.substring(split)],
        ),
      );
      final provider =
          AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

      final responses = await provider
          .streamInference(
            request: _request(),
            cancellationToken: CancellationToken(),
          )
          .toList();

      final finalResponse = responses.last;
      expect(finalResponse.isFinal, isTrue, reason: 'split=$split');
      expect(finalResponse.isError, isFalse, reason: 'split=$split');
      expect(finalResponse.terminalState, InferenceTerminalState.success,
          reason: 'split=$split');
      expect(finalResponse.tokensGenerated, 12, reason: 'split=$split');
      expect(
        responses
            .where((response) => !response.isFinal)
            .map((response) => response.text)
            .join(),
        expected,
        reason: 'streamed tokens split=$split',
      );
      expect(finalResponse.text, expected,
          reason: 'final snapshot split=$split');
      expect(
        responses
            .expand((response) => [response.text, response.errorMessage ?? ''])
            .join(),
        isNot(contains('private plan')),
        reason: 'split=$split',
      );
    }
  });

  test('Qwen literal think tags requested in the user turn stay intact',
      () async {
    const raw = 'Esempio: <think>passaggio</think> risposta.';
    const prompt = 'Mostra il tag <think> e </think> in un esempio.';
    final delegate = _ScriptedDelegate(
      () => _rawResponses(
        raw,
        tokenParts: ['Esempio: <thi', 'nk>passaggio', '</think> risposta.'],
      ),
    );
    final provider =
        AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

    final responses = await provider
        .streamInference(
          request: _request(prompt: prompt),
          cancellationToken: CancellationToken(),
        )
        .toList();

    expect(
      responses
          .where((response) => !response.isFinal)
          .map((r) => r.text)
          .join(),
      raw,
    );
    expect(responses.last.text, raw);
    expect(responses.last.isError, isFalse);
  });

  test('non-Qwen model output is not rewritten by Qwen cleanup', () async {
    const raw = '<think>passaggio privato</think>Risposta finale';
    final delegate = _ScriptedDelegate(
      () => _rawResponses(raw, tokenParts: [raw]),
    );
    final provider =
        AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

    final responses = await provider
        .streamInference(
          request: _request(modelId: 'phi3_5_mini'),
          cancellationToken: CancellationToken(),
        )
        .toList();

    expect(
      responses
          .where((response) => !response.isFinal)
          .map((r) => r.text)
          .join(),
      raw,
    );
    expect(responses.last.text, raw);
  });

  test('Qwen reasoning-only truncation becomes an explicit incomplete answer',
      () async {
    for (final includeFinal in [true, false]) {
      final delegate = _ScriptedDelegate(
        () => _rawResponses(
          '<think>solo ragionamento senza risposta',
          tokenParts: ['<think>', 'solo ragionamento senza risposta'],
          includeFinal: includeFinal,
        ),
      );
      final provider =
          AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

      final responses = await provider
          .streamInference(
            request: _request(),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(responses, hasLength(1), reason: 'includeFinal=$includeFinal');
      final finalResponse = responses.single;
      expect(finalResponse.isFinal, isTrue);
      expect(finalResponse.isError, isTrue);
      expect(finalResponse.text, isEmpty);
      expect(finalResponse.errorMessage, contains('reasoning budget'));
      expect(
        responses
            .expand((response) => [response.text, response.errorMessage ?? ''])
            .join(),
        isNot(contains('solo ragionamento')),
      );
    }
  });

  test('Qwen final snapshot preserves sanitized trailing visible content',
      () async {
    final delegate = _ScriptedDelegate(
      () async* {
        yield InferenceResponse.token(text: 'OK', model: 'qwen3_4b');
        yield InferenceResponse.finalChunk(
          text: 'OK<',
          tokensGenerated: 3,
          model: 'qwen3_4b',
        );
      },
    );
    final provider =
        AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

    final responses = await provider
        .streamInference(
          request: _request(),
          cancellationToken: CancellationToken(),
        )
        .toList();

    expect(
      responses
          .where((response) => !response.isFinal)
          .map((r) => r.text)
          .join(),
      'OK',
    );
    expect(responses.last.text, 'OK<');
    expect(responses.last.isError, isFalse);
  });

  test('Qwen final-only answer and runtime notices stay ordered', () async {
    final delegate = _ScriptedDelegate(
      () async* {
        yield InferenceResponse.notice('loading');
        yield InferenceResponse.finalChunk(
          text: '<think>ragionamento</think>Risposta',
          tokensGenerated: 4,
          model: 'qwen3_4b',
        );
      },
    );
    final provider =
        AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

    final responses = await provider
        .streamInference(
          request: _request(),
          cancellationToken: CancellationToken(),
        )
        .toList();

    expect(responses, hasLength(2));
    expect(responses.first.runtimeNotice, 'loading');
    expect(responses.last.text, 'Risposta');
    expect(responses.last.isError, isFalse);
  });

  test('Qwen backend errors are forwarded instead of mislabeled incomplete',
      () async {
    final delegate = _ScriptedDelegate(
      () async* {
        yield InferenceResponse.token(text: '<think>', model: 'qwen3_4b');
        yield InferenceResponse.error('backend failed');
      },
    );
    final provider =
        AssistantWebContinuationLocalRuntimeProvider(delegate: delegate);

    final responses = await provider
        .streamInference(
          request: _request(),
          cancellationToken: CancellationToken(),
        )
        .toList();

    expect(responses, hasLength(1));
    expect(responses.single.isError, isTrue);
    expect(responses.single.errorMessage, 'backend failed');
  });
  test('canonical final replaces a normalized shorter or non-prefix snapshot',
      () async {
    const raw = '<think>private plan</think>  OK answer';
    for (final snapshot in [
      'OK answer',
      'A different canonical answer that is longer than the entire raw stream',
    ]) {
      final provider = AssistantWebContinuationLocalRuntimeProvider(
        delegate: _ScriptedDelegate(() async* {
          yield InferenceResponse.token(text: raw, model: 'qwen3_4b');
          yield InferenceResponse.finalChunk(
            text: snapshot,
            tokensGenerated: 12,
            model: 'qwen3_4b',
            providerId: 'local',
          );
        }),
      );
      final responses = await provider
          .streamInference(
                request: _request(),
                cancellationToken: CancellationToken(),
              )
          .toList();
      expect(responses.first.text, 'OK answer');
      expect(responses.last.text, snapshot);
      expect(responses.last.terminalState, InferenceTerminalState.success);
      expect(responses.last.providerId, 'local');
    }
  });

  test('Android partial final preserves each typed failure and metadata',
      () async {
    for (final state in [
      InferenceTerminalState.failed,
      InferenceTerminalState.timeout,
      InferenceTerminalState.cancelled,
      InferenceTerminalState.modelUnavailable,
    ]) {
      for (final raw in [
        '<think>private plan</think>Visible partial',
        '<think>private plan',
      ]) {
        final provider = AssistantWebContinuationLocalRuntimeProvider(
          delegate: _ScriptedDelegate(() async* {
            yield InferenceResponse.token(text: raw, model: 'qwen3_4b');
            // Mirrors Android's finishWithPartialOrRuntimeError boundary:
            // a non-error final response can carry a failed terminalState.
            yield InferenceResponse(
              text: raw,
              model: 'qwen3_4b',
              providerId: 'local',
              timestamp: 123,
              tokensGenerated: 7,
              isFinal: true,
              terminalState: state,
            );
          }),
        );
        final responses = await provider
            .streamInference(
                request: _request(),
                cancellationToken: CancellationToken(),
              )
            .toList();
        final result = responses.last;
        expect(result.text, raw.contains('</think>') ? 'Visible partial' : '');
        expect(result.isFinal, isTrue);
        expect(result.isError, isFalse);
        expect(result.terminalState, state);
        expect(result.tokensGenerated, 7);
        expect(result.timestamp, 123);
        expect(result.model, 'qwen3_4b');
        expect(result.providerId, 'local');
        expect(responses.map((response) => response.text).join(),
            isNot(contains('private plan')));
      }
    }
  });

  test('cancelled Qwen stream ending during reasoning retains cancellation',
      () async {
    final token = CancellationToken();
    final provider = AssistantWebContinuationLocalRuntimeProvider(
      delegate: _ScriptedDelegate(() async* {
        yield InferenceResponse.token(text: '<think>private plan');
        token.cancel();
      }),
    );
    final responses = await provider
        .streamInference(
            request: _request(),
            cancellationToken: token,
          )
        .toList();
    expect(responses, hasLength(1));
    expect(responses.single.terminalState, InferenceTerminalState.cancelled);
    expect(responses.single.isError, isTrue);
    expect(responses.single.text, isEmpty);
  });

  test('Qwen stream closing without terminal response is explicitly failed',
      () async {
    final provider = AssistantWebContinuationLocalRuntimeProvider(
      delegate: _ScriptedDelegate(() async* {
        yield InferenceResponse.token(text: 'Visible partial');
      }),
    );
    final responses = await provider
        .streamInference(
                request: _request(),
                cancellationToken: CancellationToken(),
              )
        .toList();
    expect(responses.first.text, 'Visible partial');
    expect(responses.last.terminalState, InferenceTerminalState.failed);
    expect(responses.last.isError, isTrue);
  });

}
