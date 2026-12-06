import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const root = 'lib/core/runtime/inference/android/streaming/';

  test('stream cleanup releases claimed slot and monitor before queue exit', () {
    final source = File(
      '${root}android_ffi_runtime_provider_streaming.part.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final cleanup = source.indexOf('// Even a failed native shutdown');
    expect(cleanup, greaterThanOrEqualTo(0));
    final end = source.indexOf('});', cleanup);
    expect(end, greaterThan(cleanup));
    final block = source.substring(cleanup, end);
    expect(block, contains('_activeInferenceSessions.contains(sessionId)'));
    expect(block, contains('_releaseInferenceSlot(sessionId)'));
    expect(block, contains('} finally {'));
    expect(block, contains('resources.release();'));
    expect(source, isNot(contains('pollingLoopEntered')));
  });

  test('terminal reset failures still free native token buffer', () {
    final source = File(
      '${root}android_ffi_runtime_provider_terminal_state.part.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    expect(source, contains('await _safeResetRuntime('));
    expect(source, contains('} finally {\n      calloc.free(context.tokenBufRaw);\n    }'));
  });
}
