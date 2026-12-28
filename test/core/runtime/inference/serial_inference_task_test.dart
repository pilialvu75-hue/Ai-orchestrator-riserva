import 'dart:async';

import 'package:ai_orchestrator/core/runtime/inference/serial_inference_task.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('waits for the preceding task before starting', () async {
    final previous = Completer<void>();
    var started = false;
    final task = runSerialInferenceTask(previous.future, () async {
      started = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(started, isFalse);
    previous.complete();
    await task;
    expect(started, isTrue);
  });

  test('preserves task errors and permits the next request', () async {
    final error = StateError('generation failed');
    final failed = runSerialInferenceTask(Future<void>.value(), () async {
      throw error;
    });
    await expectLater(failed, throwsA(same(error)));
    var recovered = false;
    await runSerialInferenceTask(failed, () async {
      recovered = true;
    });
    expect(recovered, isTrue);
  });

  test('four queued tasks stay ordered and recover through two failures', () async {
    const waitLimit = Duration(seconds: 3);
    final predecessor = Completer<void>();
    final firstStarted = Completer<void>();
    final firstRelease = Completer<void>();
    final secondStarted = Completer<void>();
    final secondRelease = Completer<void>();
    final fourthStarted = Completer<void>();
    final fourthRelease = Completer<void>();
    final asyncError = StateError('queued generation failed');
    final syncError = StateError('queued startup failed');
    final events = <String>[];
    var active = 0;
    var maxActive = 0;

    void enter(int task) {
      events.add('start$task');
      active++;
      if (active > maxActive) maxActive = active;
    }

    void leave(int task) {
      events.add('end$task');
      active--;
    }

    Future<void> gatedAction(
      int task,
      Completer<void> started,
      Completer<void> release, {
      Object? failure,
    }) async {
      enter(task);
      started.complete();
      try {
        await release.future;
        if (failure != null) throw failure;
      } finally {
        leave(task);
      }
    }

    // Queue every future before allowing the predecessor to complete.
    final first = runSerialInferenceTask(predecessor.future, () =>
        gatedAction(1, firstStarted, firstRelease));
    final second = runSerialInferenceTask(first, () =>
        gatedAction(2, secondStarted, secondRelease, failure: asyncError));
    final third = runSerialInferenceTask(second, () {
      enter(3);
      try {
        throw syncError;
      } finally {
        leave(3);
      }
    });
    final fourth = runSerialInferenceTask(third, () =>
        gatedAction(4, fourthStarted, fourthRelease));
    final secondFailure = expectLater(second, throwsA(same(asyncError)));
    final thirdFailure = expectLater(third, throwsA(same(syncError)));
    addTearDown(() async {
      for (final gate in [predecessor, firstRelease, secondRelease, fourthRelease]) {
        if (!gate.isCompleted) gate.complete();
      }
      await Future.wait([first, secondFailure, thirdFailure, fourth]).timeout(waitLimit);
    });

    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
    predecessor.complete();
    await firstStarted.future.timeout(waitLimit);
    expect(events, ['start1']);
    expect(active, 1);
    firstRelease.complete();
    await first.timeout(waitLimit);
    await secondStarted.future.timeout(waitLimit);
    expect(events, ['start1', 'end1', 'start2']);
    expect(active, 1);
    secondRelease.complete();
    await secondFailure.timeout(waitLimit);
    await thirdFailure.timeout(waitLimit);
    await fourthStarted.future.timeout(waitLimit);
    expect(events, ['start1', 'end1', 'start2', 'end2', 'start3', 'end3', 'start4']);
    expect(active, 1);
    fourthRelease.complete();
    await fourth.timeout(waitLimit);
    expect(events, [
      'start1', 'end1', 'start2', 'end2', 'start3', 'end3', 'start4', 'end4',
    ]);
    expect(active, 0);
    expect(maxActive, 1);
  });

  test('also reports synchronous action failures', () async {
    final error = StateError('startup failed');
    await expectLater(
      runSerialInferenceTask(Future<void>.value(), () => throw error),
      throwsA(same(error)),
    );
  });
}
