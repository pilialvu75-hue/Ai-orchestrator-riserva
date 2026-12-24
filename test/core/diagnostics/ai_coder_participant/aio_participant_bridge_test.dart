import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/core/diagnostics/ai_coder_participant/aio_participant_bridge.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native pairing isolates one explicit LOCAL turn, rejects cloud and replay',
      () async {
    final entered = Completer<InferenceRequest>();
    final allowFinish = Completer<void>();
    var calls = 0;
    final dispatcher = AioParticipantLocalDispatcher(
      loadSelected: () async => const AioParticipantModel('test_model', 'fixture.gguf'),
      infer: (request) async* {
        calls++;
        entered.complete(request);
        await allowFinish.future;
        yield InferenceResponse.token(text: 'Ciao', model: 'test_model');
        yield InferenceResponse.finalChunk(
            text: 'Ciao mondo', tokensGenerated: 2, model: 'test_model');
      },
    );
    final key = AioParticipantBridgeServer.freshKey();
    final server = AioParticipantBridgeServer(token: key, dispatcher: dispatcher, port: 0);
    await server.start();
    final client = HttpClient();
    addTearDown(() async {
      if (!allowFinish.isCompleted) allowFinish.complete();
      client.close(force: true);
      await server.stop();
    });
    final url = 'http://127.0.0.1:${server.boundPort}/v1/participant';
    Future<(int, Map<String, dynamic>)> send(String method, String path,
        {Map<String, dynamic>? body, String? token, String? origin}) async {
      final request = await client.openUrl(method, Uri.parse('$url$path'));
      request.followRedirects = false;
      if (token != null) request.headers.set('Authorization', 'Bearer $token');
      if (origin != null) request.headers.set('Origin', origin);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      final parsed = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      return (response.statusCode, parsed);
    }
    const id = 'request-owner-000001';
    Map<String, dynamic> body(String mode, {String text = 'Ciao', String request = id}) => {
      'request_id': request, 'mode': mode, 'prompt': text,
      'expected_model_id': 'test_model',
    };
    expect((await send('GET', '/instance')).$1, 401);
    expect((await send('GET', '/instance', token: 'wrong')).$1, 401);
    expect((await send('GET', '/instance', token: key, origin: 'https://example.test')).$1, 403);
    final capability = await send('GET', '/instance', token: key);
    expect(capability.$2['enabled_modes'], ['local']);
    expect(capability.$2['unsupported_modes'], ['cloud', 'hybrid']);
    expect(capability.$2['selected_model_id'], 'test_model');
    expect(jsonEncode(capability.$2), isNot(contains('fixture.gguf')));
    expect(jsonEncode(capability.$2), isNot(contains(key)));
    for (final mode in ['cloud', 'hybrid']) {
      expect((await send('POST', '/requests', token: key, body: body(mode))).$2['error'],
          'mode_not_enabled');
    }
    expect((await send('POST', '/requests', token: key,
        body: {...body('local'), 'history': ['private']})).$1, 400);
    expect(calls, 0);
    expect((await send('POST', '/requests', token: key, body: body('local'))).$1, 202);
    final request = await entered.future;
    expect(request.requestId, id);
    expect(request.sessionId, contains(server.instanceId));
    expect(request.sessionId, contains(id));
    expect(request.prompt, 'Ciao');
    expect(request.routeDirective, InferenceRouteDirective.localOnly);
    expect(request.context, isEmpty);
    expect(request.isOffline, true);
    expect(request.allowWebSearchTool, false);
    expect(request.allowCloudProviderFailover, false);
    expect(request.trustedCloudSourceEvidence, isNull);
    expect(request.modelId, 'test_model');
    expect(request.modelPath, 'fixture.gguf');
    expect(request.preserveMaxTokens, true);
    expect(request.maxTokens, 256);
    expect((await send('POST', '/requests', token: key, body: body('local'))).$1, 200);
    expect((await send('POST', '/requests', token: key,
        body: body('local', text: 'different'))).$2['error'], 'request_identity_conflict');
    expect((await send('POST', '/requests', token: key,
        body: body('local', request: 'request-owner-000002'))).$2['error'], 'participant_busy');
    allowFinish.complete();
    Map<String, dynamic> completed = {};
    for (var i = 0; i < 50; i++) {
      completed = (await send('GET', '/requests/$id', token: key)).$2;
      if (completed['status'] == 'completed') break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(completed['status'], 'completed');
    expect(completed['answer'], 'Ciao mondo');
    expect(completed['model_id'], 'test_model');
    expect(calls, 1);
    expect((await send('POST', '/requests', token: key, body: body('local'))).$2['answer'], 'Ciao mondo');
    expect(calls, 1);
  });

  test('explicit cancel waits for runtime cleanup, revocation invalidates pairing',
      () async {
    final entered = Completer<InferenceRequest>();
    final cancelled = Completer<void>();
    final cleanup = Completer<void>();
    final dispatcher = AioParticipantLocalDispatcher(
      loadSelected: () async => const AioParticipantModel('test_model', 'fixture.gguf'),
      infer: (request) async* {
        final token = request.callerCancellationToken!;
        void listener() => cancelled.complete();
        token.onCancel(listener);
        entered.complete(request);
        try {
          await cancelled.future;
          yield InferenceResponse.error('cancelled',
              state: InferenceTerminalState.cancelled);
          await cleanup.future;
        } finally {
          token.removeOnCancel(listener);
        }
      },
    );
    final key = AioParticipantBridgeServer.freshKey();
    final server = AioParticipantBridgeServer(token: key, dispatcher: dispatcher, port: 0);
    await server.start();
    final client = HttpClient();
    addTearDown(() async {
      if (!cleanup.isCompleted) cleanup.complete();
      client.close(force: true);
      await server.stop();
    });
    final url = 'http://127.0.0.1:${server.boundPort}/v1/participant';
    Future<Map<String, dynamic>> send(String method, String path, {Object? body}) async {
      final request = await client.openUrl(method, Uri.parse('$url$path'));
      request.headers.set('Authorization', 'Bearer $key');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      } else if (method == 'POST') {
        request.contentLength = 0;
      }
      final response = await request.close();
      return jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
    }
    const id = 'request-owner-000003';
    await send('POST', '/requests', body: {
      'request_id': id, 'mode': 'local', 'expected_model_id': 'test_model', 'prompt': 'test',
    });
    final request = await entered.future;
    final stopping = await send('POST', '/requests/$id/cancel');
    expect(request.callerCancellationToken!.isCancelled, true);
    expect(stopping['status'], 'cancel_requested');
    expect((await send('GET', '/requests/$id'))['status'], 'cancel_requested');
    expect((await send('GET', '/requests/$id'))['answer'], isNull);
    cleanup.complete();
    Map<String, dynamic> result = {};
    for (var i = 0; i < 50; i++) {
      result = await send('GET', '/requests/$id');
      if (result['status'] == 'cancelled') break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(result['status'], 'cancelled');
    expect(result['answer'], isNull);
    await server.stop();
    expect(server.isRunning, false);
    await expectLater(server.start(), throwsStateError);
  });

  test('wrong selected model never calls inference', () async {
    var calls = 0;
    final dispatcher = AioParticipantLocalDispatcher(
      loadSelected: () async => const AioParticipantModel('different', 'fixture.gguf'),
      infer: (_) async* { calls++; },
    );
    final token = CancellationToken();
    await expectLater(dispatcher.reply(
      requestId: 'request-owner-000004', pairingId: 'fixture-pairing',
      expectedModel: 'test_model', prompt: 'test', cancellation: token,
    ), throwsA(isA<AioParticipantFailure>().having((e) => e.code, 'code',
        'selected_model_changed_or_unavailable')));
    expect(calls, 0);
  });
}
