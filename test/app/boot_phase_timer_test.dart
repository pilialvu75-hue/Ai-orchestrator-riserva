import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/app/boot_phase_timer.dart';

void main() {
  test('awaits readiness and measures a completed phase once', () async {
    final release = Completer<int>();
    final events = <String>[];
    var done = false;
    final future = timeBootPhase('database', () => release.future,
      emit: events.add).then((value) { done = true; return value; });
    await Future<void>.delayed(Duration.zero);
    expect(done, isFalse);
    expect(events, isEmpty);
    release.complete(42);
    expect(await future, 42);
    expect(events.single, matches(RegExp(r'^\[BOOT_PHASE\] phase=database elapsed_ms=\d+ outcome=ok$')));
  });
  test('retains task failure, excludes details, ignores sink failure', () async {
    final events = <String>[];
    final error = StateError('sensitive raw data');
    await expectLater(timeBootPhase('runtime_mode', () async => throw error,
      emit: events.add), throwsA(same(error)));
    expect(events.single, matches(RegExp(r'^\[BOOT_PHASE\] phase=runtime_mode elapsed_ms=\d+ outcome=error$')));
    expect(await timeBootPhase('database', () async => 5,
      emit: (_) => throw StateError('no sink')), 5);
  });
}
