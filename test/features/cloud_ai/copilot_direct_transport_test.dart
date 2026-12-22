import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_official_capability.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_windows_metadata_runner.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/models/ai_request_model.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/gemini_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/openai_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/repositories/ai_repository_impl.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AiRepositoryImpl _repository(http.Client client) => AiRepositoryImpl(
      openAiDataSource: OpenAiDataSource(apiKey: 'unused'),
      geminiDataSource: GeminiDataSource(apiKey: 'unused'),
      claudeDataSource: ClaudeDataSource(apiKey: 'unused'),
      copilotDataSource: CopilotDataSource(
        apiKeyProvider: () => 'fixture-only',
        httpClient: client,
      ),
    );


const _sealedImageFixture = [3, 5, 8, 13];
const _availableMetadata =
    '{"status":"catalog_received","requestedModelAvailable":true}';

class _SealedImageFixture implements SealedCopilotMetadataImage {
  _SealedImageFixture(this.process, {this.bytes = _sealedImageFixture});

  final _MetadataProcessFixture process;
  final List<int> bytes;
  bool started = false;
  bool closed = false;

  @override
  Stream<List<int>> get imageBytes => Stream.value(bytes);

  @override
  Future<LocalCopilotMetadataProcess> startReadOnly() async {
    started = true;
    return process;
  }

  @override
  Future<void> close() async => closed = true;
}

class _MetadataProcessFixture implements LocalCopilotMetadataProcess {
  _MetadataProcessFixture(this.stdout, {this.code = 0});

  @override
  final Stream<List<int>> stdout;
  final int code;
  bool closed = false;

  @override
  Future<int> get exitCode async => code;

  @override
  Future<void> close() async => closed = true;
}

void main() {
  group('Windows local Copilot metadata process', () {
    final pin = sha256.convert(_sealedImageFixture).toString();
    const model = 'gpt-6.2-sol';

    test('missing release pin and Android never open an image', () async {
      Future<SealedCopilotMetadataImage?> forbiddenOpen() async =>
          fail('must not inspect any executable');
      final unprovisioned = CopilotWindowsMetadataRunner(
        isWindows: true,
        releaseSha256: null,
        openSealedImage: forbiddenOpen,
      ).buildProbe();
      expect(await unprovisioned.checkModel(model),
          CopilotOfficialCapability.unavailable);

      final android = CopilotWindowsMetadataRunner(
        isWindows: false,
        releaseSha256: pin,
        openSealedImage: forbiddenOpen,
      ).buildProbe();
      expect(await android.checkModel(model),
          CopilotOfficialCapability.unsupportedPlatform);
    });

    test('wrong image hash is closed without spawning a process', () async {
      final child = _MetadataProcessFixture(Stream.value(<int>[]));
      final image = _SealedImageFixture(child, bytes: [1, 2, 3]);
      final probe = CopilotWindowsMetadataRunner(
        isWindows: true,
        releaseSha256: pin,
        openSealedImage: () async => image,
      ).buildProbe();

      expect(await probe.checkModel(model),
          CopilotOfficialCapability.inconclusive);
      expect(image.started, isFalse);
      expect(image.closed, isTrue);
    });

    test('selected model metadata reaches only the explicit data entry', () async {
      final process = _MetadataProcessFixture(
        Stream.value(utf8.encode(_availableMetadata)),
      );
      final image = _SealedImageFixture(process);
      final source = CopilotDataSource(
        officialCapabilityProbe: CopilotWindowsMetadataRunner(
          isWindows: true,
          releaseSha256: pin,
          openSealedImage: () async => image,
        ).buildProbe(),
        httpClient: MockClient((_) async => fail('no direct HTTP')),
      );

      expect(
        await source.checkOfficialModel(
          const AiRequestModel(prompt: '', modelId: model),
        ),
        CopilotOfficialCapability.modelAvailable,
      );
      expect(image.started && image.closed && process.closed, isTrue);
    });

    test('overflow or contradictory exit result is never trusted', () async {
      for (final record in [
        (List<int>.filled(513, 33), 0),
        (utf8.encode(_availableMetadata), 1),
      ]) {
        final process =
            _MetadataProcessFixture(Stream.value(record.$1), code: record.$2);
        final image = _SealedImageFixture(process);
        final probe = CopilotWindowsMetadataRunner(
          isWindows: true,
          releaseSha256: pin,
          openSealedImage: () async => image,
        ).buildProbe();
        expect(await probe.checkModel(model),
            CopilotOfficialCapability.inconclusive);
        expect(image.closed && process.closed, isTrue);
      }
    });

    test('stall is bounded and closes the process job and image', () async {
      final stdout = StreamController<List<int>>();
      final started = Completer<void>();
      final process = _MetadataProcessFixture(stdout.stream);
      final image = _SealedImageFixture(process);
      final probe = CopilotWindowsMetadataRunner(
        isWindows: true,
        releaseSha256: pin,
        deadline: const Duration(milliseconds: 150),
        openSealedImage: () async {
          started.complete();
          return image;
        },
      ).buildProbe();
      final check = probe.checkModel(model);
      await started.future;
      expect(await check, CopilotOfficialCapability.inconclusive);
      expect(image.started && image.closed && process.closed, isTrue);
      await stdout.close();
    });
  });

  test('Copilot data entry checks only the configured SDK model', () async {
    var runs = 0;
    final source = CopilotDataSource(
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: true,
        readVerifiedComparatorOutput: () async {
          runs++;
          return utf8.encode(
            '{"status":"catalog_received","requestedModelAvailable":false}',
          );
        },
      ),
      httpClient: MockClient((_) async => fail('No direct HTTP permitted')),
    );
    expect(
      await source.checkOfficialModel(
        const AiRequestModel(prompt: '', modelId: 'other-model'),
      ),
      CopilotOfficialCapability.inconclusive,
    );
    expect(runs, 0);
    expect(
      await source.checkOfficialModel(
        const AiRequestModel(prompt: '', modelId: 'gpt-6.2-sol'),
      ),
      CopilotOfficialCapability.modelUnavailable,
    );
    expect(runs, 1);
  });

  test('Copilot capability does not run on Android or without a runner',
      () async {
    const request = AiRequestModel(prompt: '', modelId: 'gpt-6.2-sol');
    expect(await CopilotDataSource().checkOfficialModel(request),
        CopilotOfficialCapability.unavailable);
    final unsupported = CopilotDataSource(
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: false,
        readVerifiedComparatorOutput: () async =>
            fail('Unsupported platform must not run a helper'),
      ),
    );
    expect(await unsupported.checkOfficialModel(request),
        CopilotOfficialCapability.unsupportedPlatform);
  });

  test('Copilot capability rejects unexpected stdout fields', () async {
    final probe = CopilotOfficialCapabilityProbe(
      isWindows: true,
      readVerifiedComparatorOutput: () async => utf8.encode(
        '{"status":"catalog_received","requestedModelAvailable":true,'
        '"account":"must not surface"}',
      ),
    );
    expect(await probe.checkModel('gpt-6.2-sol'),
        CopilotOfficialCapability.inconclusive);
  });

  test('existing completion never calls the read-only capability runner',
      () async {
    final source = CopilotDataSource(
      apiKeyProvider: () => 'fixture-only',
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: true,
        readVerifiedComparatorOutput: () async =>
            fail('An ordinary reply must not run the comparator'),
      ),
      httpClient: MockClient((_) async => http.Response(
            '{"model":"fixture","choices":[{"message":{"content":"ok"}}]}',
            200,
          )),
    );
    final response = await source.complete(
      const AiRequestModel(prompt: 'hello', modelId: 'gpt-6.2-sol'),
    );
    expect(response.text, 'ok');
  });
  test('manual Copilot rejects the retired default without sending', () async {
    final repository = _repository(
      MockClient((_) async => fail('The retired model must not be sent.')),
    );
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello'),
    );

    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.unsupported);
      expect(cloud.statusCode, isNull);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('retired GPT-5.6 Terra'));
    }, (_) => fail('Retired model must not report a response.'));
  });

  test('manual direct HTTP 400 is actionable but not guessed', () async {
    var requests = 0;
    final repository = _repository(MockClient((request) async {
      requests++;
      expect((jsonDecode(request.body) as Map<String, dynamic>)['model'],
          'fixture-model');
      return http.Response('private upstream text', 400);
    }));

    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );

    expect(requests, 1);
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.other);
      expect(cloud.statusCode, 400);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('official Copilot client'));
      expect(cloud.message, isNot(contains('private upstream text')));
    }, (_) => fail('HTTP 400 must not report success.'));
  });

  final structuredErrors = <(String, Object?, CloudFailureKind, String)>[
    ('model_not_found', 'model', CloudFailureKind.unsupported,
        'selected model is unavailable'),
    ('unsupported_parameter', 'max_tokens', CloudFailureKind.other,
        'rejected the output-length option'),
    ('unsupported_value', 'temperature', CloudFailureKind.other,
        'rejected the temperature option'),
    ('unsupported_parameter', 'not-an-allowlisted-field', CloudFailureKind.other,
        'official Copilot client'),
    ('unverified_code', 'temperature', CloudFailureKind.other,
        'official Copilot client'),
  ];
  for (final (code, param, kind, expected) in structuredErrors) {
    test('Copilot 400 keeps only fixed diagnostic text: $code/$param',
        () async {
      const privateText = 'private text from the provider';
      var requests = 0;
      final repository = _repository(MockClient((_) async {
        requests++;
        return http.Response(
          jsonEncode({
            'error': {'code': code, 'param': param, 'message': privateText},
          }),
          400,
        );
      }));
      final result = await repository.sendQueryWithProvider(
        'copilot',
        const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
      );
      expect(requests, 1);
      result.fold((failure) {
        final cloud = failure as CloudFailure;
        expect(cloud.kind, kind);
        expect(cloud.statusCode, 400);
        expect(cloud.retryable, isFalse);
        expect(cloud.message, contains(expected));
        expect(cloud.message, isNot(contains(privateText)));
      }, (_) => fail('HTTP 400 must not report success.'));
    });
  }

  test('oversized Copilot 400 body remains opaque', () async {
    final repository = _repository(MockClient((_) async {
      return http.Response(
        jsonEncode({
          'error': {'code': 'model_not_found', 'message': 's' * 8200},
        }),
        400,
      );
    }));
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.other);
      expect(cloud.message, contains('official Copilot client'));
    }, (_) => fail('HTTP 400 must not report success.'));
  });

  test('a successful explicitly selected model is unchanged', () async {
    final repository = _repository(MockClient((request) async {
      expect((jsonDecode(request.body) as Map<String, dynamic>)['model'],
          'fixture-model');
      return http.Response(
        '{"model":"fixture-model","choices":[{"message":{"content":"hello"},"finish_reason":"stop"}]}',
        200,
      );
    }));

    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );

    result.fold((_) => fail('Successful explicit-model response was lost.'),
        (response) => expect(response.text, 'hello'));
  });
}
