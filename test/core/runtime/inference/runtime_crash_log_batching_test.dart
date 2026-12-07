import 'dart:io';
import 'dart:ui' show AppExitResponse, AppLifecycleState;

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _TestPathProvider(this.path);
  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final log = RuntimeEventLog.instance;
  late Directory dir;
  late File file;
  late PathProviderPlatform original;

  setUp(() async {
    original = PathProviderPlatform.instance;
    dir = await Directory.systemTemp.createTemp('runtime-log-batch-');
    PathProviderPlatform.instance = _TestPathProvider(dir.path);
    await log.initPersistence();
    await log.clearPersistedLog();
    log.clear();
    file = File('${dir.path}/runtime_crash_log.txt');
  });

  tearDown(() async {
    await log.clearPersistedLog();
    log.clear();
    PathProviderPlatform.instance = original;
    await dir.delete(recursive: true);
  });

  test('numeric token timing batches but unknown token markers flush', () async {
    log.emit('[GENERATION_START] timing_case');
    final before = file.readAsStringSync();
    for (var i = 1; i <= 24; i++) {
      log.emit('[TOKEN_EVAL] token_index=$i elapsed_ms=100');
    }
    expect(file.readAsStringSync(), before);
    log.emit('[TOKEN_EVAL] token_index=25 elapsed_ms=100 error=true');
    final persisted = file.readAsStringSync();
    expect(persisted, contains('token_index=24 elapsed_ms=100'));
    expect(persisted, contains('error=true'));
  });

  test('explicit nonterminal token telemetry batches without delaying boundaries', () {
    log.emit('[GENERATION_START] typed-case');
    final before = file.readAsStringSync();
    log.emit('[DART_TOKEN_RECEIVED] elapsed_ms=12', routineTokenTelemetry: true);
    log.emit('[TOKEN_DECODE] token_index=1 chars=3 text="abc"',
      routineTokenTelemetry: true);
    log.emit('[FFI_TOKEN] session=1 chars=3', routineTokenTelemetry: true);
    expect(file.readAsStringSync(), before);
    log.emit('[NATIVE_CONTEXT_FAILURE] typed-case', routineTokenTelemetry: true);
    final persisted = file.readAsStringSync();
    expect(persisted, contains('[DART_TOKEN_RECEIVED]'));
    expect(persisted, contains('[TOKEN_DECODE]'));
    expect(persisted, contains('[FFI_TOKEN]'));
    expect(persisted, contains('[NATIVE_CONTEXT_FAILURE]'));
    expect(persisted.indexOf('[TOKEN_DECODE]'),
        lessThan(persisted.indexOf('[NATIVE_CONTEXT_FAILURE]')));
  });

  test('complete successful Android token delivery batches until terminal boundary', () {
    log.emit('[GENERATION_START] full-token-path');
    final before = file.readAsStringSync();
    const iteration = [
      '[FFI_CALLBACK_ENTER] elapsed_ms=10 thread_id=1 token_id=-1 token_text_length=0 poll_iteration=2',
      '[FFI_CALLBACK_PAYLOAD] elapsed_ms=10 thread_id=1 token_id=-1 token_text_length=0 poll_iteration=2 status=1',
      '[FFI_CALLBACK_PAYLOAD] elapsed_ms=10 thread_id=1 token_id=-1 token_text_length=3 poll_iteration=2 status=1',
      '[DART_STREAM_RECEIVE] elapsed_ms=10 thread_id=1 token_id=-1 token_text_length=3 poll_iteration=2 subscription_alive=true',
      '[DART_TOKEN_RECEIVED] elapsed_ms=10',
      '[FFI_TOKEN] session=1 chars=3',
      '[TOKEN_STREAM] piece token_index=2 text="abc"',
      '[TOKEN_EVAL] token_index=2 elapsed_ms=10',
      '[TOKEN_DECODE] token_index=2 chars=3 text="abc"',
      '[TOKEN_EMIT] token_index=2 chars=3 session=1',
      '[DART_STREAM_RENDER] elapsed_ms=10 subscription_alive=true',
      '[STREAM_ADD] event=token session=1',
      '[STREAM_FLUSH] event=token session=1 flush_us=9',
    ];
    for (final event in iteration) {
      log.emit(event, routineTokenTelemetry: true);
    }
    expect(file.readAsStringSync(), before);
    log.emit('[STREAM_ADD] event=final_chunk session=1', routineTokenTelemetry: true);
    final persisted = file.readAsStringSync();
    for (final event in iteration) {
      expect(persisted, contains(event));
      expect(persisted.indexOf(event),
          lessThan(persisted.indexOf('[STREAM_ADD] event=final_chunk')));
    }
  });

  test('marked polling failures and closed streams remain immediate', () {
    for (final event in [
      '[FFI_CALLBACK_PAYLOAD] elapsed_ms=12 status=-1',
      '[FFI_CALLBACK_PAYLOAD] elapsed_ms=12 status=2',
      '[DART_STREAM_RENDER] elapsed_ms=12 subscription_alive=false',
      '[STREAM_FLUSH] event=final_chunk session=1 flush_us=9',
    ]) {
      log.emit(event, routineTokenTelemetry: true);
      expect(file.readAsStringSync(), contains(event));
    }
  });

  test('ring retains the latest 600 entries in chronological order', () {
    for (var i = 0; i < RuntimeEventLog.maxEntries + 20; i++) {
      log.emit('[TOKEN_EVAL] token_index=$i elapsed_ms=100');
    }
    final entries = log.entries;
    expect(entries, hasLength(RuntimeEventLog.maxEntries));
    expect(entries.first.message, '[TOKEN_EVAL] token_index=20 elapsed_ms=100');
    expect(entries.last.message, contains('token_index=619 '));
    expect(() => entries.clear(), throwsUnsupportedError);
    log.clear();
    expect(log.entries, isEmpty);
  });

  test('ordinary progress does not synchronously write every chunk', () async {
    log.emit('[GENERATION_START] case=batch');
    final before = file.readAsStringSync();
    final watch = Stopwatch()..start();
    for (var i = 0; i < 24; i++) {
      log.emit('[TOKEN_STREAM] case=batch chunk=$i isFinal=false isError=false');
      log.emit('[FINAL_RESPONSE] case=batch chunk=$i isFinal=false isError=false');
    }
    watch.stop();
    print('P0B_PROGRESS_EMIT_US=${watch.elapsedMicroseconds}');
    expect(log.entries, hasLength(49));
    // No event-loop yield has occurred. A progress burst must not force
    // synchronous write+flush for each of the 48 entries.
    expect(file.readAsStringSync(), before);
    final exported = await log.readPersistedLog();
    expect(exported, contains('chunk=0 isFinal=false'));
    expect(exported, contains('chunk=23 isFinal=false'));
    expect(exported.split('\n').where((line) => line.contains('case=batch')),
        hasLength(49));
  });

  test('critical boundary persists queued progress before the marker', () {
    log.emit('[TOKEN_STREAM] case=critical chunk=1 isFinal=false isError=false');
    log.emit('[NATIVE_MODEL_LOAD_BEGIN] case=critical');
    final persisted = file.readAsStringSync();
    expect(persisted, contains('chunk=1'));
    expect(persisted, contains('[NATIVE_MODEL_LOAD_BEGIN]'));
    expect(persisted.indexOf('chunk=1'),
        lessThan(persisted.indexOf('[NATIVE_MODEL_LOAD_BEGIN]')));
  });

  test('terminal and error markers are durable before return', () {
    log.emit('[TOKEN_STREAM] case=terminal isFinal=true isError=false');
    log.emit('[FINAL_RESPONSE] case=error isFinal=false isError=true');
    expect(file.readAsStringSync(), contains('case=terminal'));
    expect(file.readAsStringSync(), contains('case=error'));
  });

  test('explicit flush drains pending progress exactly once without export', () {
    log.emit('[TOKEN_EVAL] token_index=17 elapsed_ms=100');
    expect(file.readAsStringSync(), isEmpty);
    log.flushPending();
    final persisted = file.readAsStringSync();
    expect(persisted, contains('token_index=17'));
    log.flushPending();
    expect(file.readAsStringSync(), persisted);
  });

  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ]) {
    test('lifecycle ${state.name} drains buffered progress', () {
      log.emit('[TOKEN_EVAL] token_index=18 elapsed_ms=100');
      expect(file.readAsStringSync(), isEmpty);
      RuntimeEventLogLifecycleObserver(log).didChangeAppLifecycleState(state);
      expect(file.readAsStringSync(), contains('token_index=18'));
    });
  }

  test('exit request drains progress without vetoing app exit', () async {
    log.emit('[TOKEN_EVAL] token_index=19 elapsed_ms=100');
    expect(file.readAsStringSync(), isEmpty);
    final result = await RuntimeEventLogLifecycleObserver(log).didRequestAppExit();
    expect(result, AppExitResponse.exit);
    expect(file.readAsStringSync(), contains('token_index=19'));
  });

  test('inference finished remains a durable ordered boundary', () {
    log.emit('[TOKEN_EVAL] token_index=20 elapsed_ms=100');
    log.emit('[INFERENCE_FINISHED] session=diagnostic-test');
    final persisted = file.readAsStringSync();
    expect(persisted, contains('token_index=20'));
    expect(persisted, contains('[INFERENCE_FINISHED]'));
    expect(persisted.indexOf('token_index=20'),
        lessThan(persisted.indexOf('[INFERENCE_FINISHED]')));
  });

  test('timer flushes progress even without a later event', () async {
    log.emit('[TOKEN_STREAM] case=timer isFinal=false isError=false');
    expect(file.readAsStringSync(), isNot(contains('case=timer')));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(file.readAsStringSync(), contains('case=timer'));
  });

  test('count bound flushes sustained progress synchronously', () {
    for (var i = 0; i < 64; i++) {
      log.emit('[TOKEN_STREAM] case=bound chunk=$i isFinal=false isError=false');
    }
    expect(file.readAsStringSync(), contains('chunk=63'));
  });

  test('byte bound flushes large progress and unknown flags stay immediate', () {
    final payload = List.filled(24000, 'x').join();
    log.emit('[TOKEN_STREAM] case=large isFinal=false isError=false $payload');
    expect(file.readAsStringSync(), contains('case=large'));
    log.emit('[TOKEN_STREAM] case=unknown');
    expect(file.readAsStringSync(), contains('case=unknown'));
  });

  test('rotation counts UTF-8 bytes and preserves recent critical markers', () {
    const cap = 1024 * 1024;
    final payload = List.filled(8000, '界').join();
    for (var i = 0; i < 50; i++) {
      log.emit('[GENERATION_START] rotation_case=$i $payload');
    }
    final persisted = file.readAsStringSync();
    expect(persisted, contains('[LOG_TRUNCATED_TO_LIMIT_BYTES='));
    expect(persisted, contains('rotation_case=49'));
    expect(persisted, isNot(contains('rotation_case=0 ')));
    expect(file.lengthSync(), lessThanOrEqualTo(cap));
  });

  test('clear resets size accounting before the next write', () async {
    final payload = List.filled(8000, '界').join();
    for (var i = 0; i < 40; i++) {
      log.emit('[GENERATION_START] old_case=$i $payload');
    }
    await log.clearPersistedLog();
    log.emit('[GENERATION_START] case=after_clear');
    final persisted = file.readAsStringSync();
    expect(persisted, contains('case=after_clear'));
    expect(persisted, isNot(contains('old_case=')));
    expect(persisted, isNot(contains('[LOG_TRUNCATED_TO_LIMIT_BYTES=')));
  });

  test('explicit reset discards pending progress without resurrecting it', () async {
    log.emit('[TOKEN_STREAM] case=stale isFinal=false isError=false');
    await log.clearPersistedLog();
    log.emit('[GENERATION_START] case=fresh');
    final exported = await log.readPersistedLog();
    expect(exported, isNot(contains('case=stale')));
    expect(exported, contains('case=fresh'));
  });
}
