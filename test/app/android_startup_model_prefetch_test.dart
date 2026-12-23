import 'dart:async';

import 'package:ai_orchestrator/app/runtime_bootstrap.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native Android does not block ready frame on discarded prefetch', () async {
    var calls = 0;
    await prefetchSelectedModelBeforeStartup(
      isWeb: false,
      platform: TargetPlatform.android,
      prefetch: () async {
        calls++;
        throw StateError('Android prefetch must not run');
      },
    );
    expect(calls, 0);
  });

  test('desktop and web preserve the awaited prefetch behavior', () async {
    for (final (isWeb, platform) in [
      (false, TargetPlatform.windows),
      (false, TargetPlatform.linux),
      (false, TargetPlatform.macOS),
      (false, TargetPlatform.iOS),
      (true, TargetPlatform.android),
    ]) {
      final gate = Completer<void>();
      var calls = 0;
      var completed = false;
      final future = prefetchSelectedModelBeforeStartup(
        isWeb: isWeb,
        platform: platform,
        prefetch: () {
          calls++;
          return gate.future;
        },
      ).then((_) => completed = true);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(completed, isFalse);
      gate.complete();
      await future;
      expect(completed, isTrue);
    }
  });

  test('non-Android prefetch failures still reach the caller', () async {
    await expectLater(
      prefetchSelectedModelBeforeStartup(
        isWeb: false,
        platform: TargetPlatform.windows,
        prefetch: () async => throw StateError('fixture'),
      ),
      throwsStateError,
    );
  });
}
