import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const subsystemPath =
      'lib/core/runtime/inference/android/sessions/'
      'android_ffi_runtime_provider_native_session_subsystem.part.dart';

  String readSource() {
    final file = File(subsystemPath);
    expect(file.existsSync(), isTrue, reason: '$subsystemPath must exist');
    return file.readAsStringSync();
  }

  test('LRU model switch awaits graceful native-session shutdown', () {
    final source = readSource();

    expect(
      source,
      contains('Future<void> evictLeastRecentlyUsedSessionIfNeeded('),
    );
    expect(
      source,
      contains('await shutdownNativeSessionGracefully('),
      reason: 'The previous model must be cancelled and quiesced before release.',
    );
    expect(
      source,
      isNot(contains('bindings.releaseSession(evictedSessionId);')),
      reason: 'LRU eviction must never free a potentially generating session synchronously.',
    );
  });
  test('shutdown timeout fails closed and pending shutdown blocks reuse', () {
    final source = readSource();
    final wait = source.substring(source.indexOf('Future<void> _awaitSessionTermination('));
    expect(wait, contains("throw StateError('Previous local generation has not stopped safely.')"));
    expect(source, contains('_pendingShutdowns[sessionId] = effectiveModelPath'));
    expect(source, contains("reason: 'retry_pending_shutdown'"));
    expect(source, contains('_pendingShutdowns.remove(sessionId)'));
    expect(source, isNot(contains('_owner._nativeSessionsByModel.clear()')));
  });
}
