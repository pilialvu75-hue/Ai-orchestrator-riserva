import 'package:ai_orchestrator/core/runtime/inference/runtime_session_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('completed waiter cannot orphan the engine', () async {
    final manager = RuntimeSessionManager();
    final owner = manager.startSession('owner');
    expect(await manager.acquireLocal(owner), isTrue);
    final abandoned = manager.startSession('abandoned');
    final waiting = manager.acquireLocal(abandoned);
    manager.complete(abandoned);
    expect(await waiting, isFalse);
    expect(await manager.acquireLocal(abandoned), isFalse);
    final next = manager.startSession('next');
    final ready = manager.acquireLocal(next);
    manager.complete(owner);
    expect(await ready, isTrue);
    manager.complete(next);
    expect(manager.activeSession, isNull);
  });

  test('duplicate acquisition never queues a second lease', () async {
    final manager = RuntimeSessionManager();
    final owner = manager.startSession('owner');
    expect(await manager.acquireLocal(owner), isTrue);
    expect(await manager.acquireLocal(owner), isTrue);
    final next = manager.startSession('next');
    final waiting = manager.acquireLocal(next);
    final duplicate = manager.acquireLocal(next);
    expect(identical(waiting, duplicate), isTrue);
    manager.complete(owner);
    expect(await waiting, isTrue);
    expect(await duplicate, isTrue);
    manager.complete(next);
    final probe = manager.startSession('probe');
    expect(await manager.acquireLocal(probe), isTrue);
    manager.complete(probe);
  });

  test('repeated mixed bursts leave no stranded owner or waiter', () async {
    final manager = RuntimeSessionManager();
    var grants = 0;
    for (var round = 0; round < 20; round++) {
      final owner = manager.startSession('owner');
      expect(await manager.acquireLocal(owner), isTrue);
      final sessions = List.generate(40, (i) => manager.startSession('job-$i'));
      final waits = sessions.map(manager.acquireLocal).toList();
      for (var i = 0; i < sessions.length; i++) {
        if (i % 4 == 0) {
          manager.cancel(sessions[i].sessionId);
        } else if (i % 4 == 1) {
          manager.complete(sessions[i]);
        }
      }
      final replacement = manager.startSession('job-3');
      final replacementWait = manager.acquireLocal(replacement);
      manager.complete(owner);
      for (var i = 0; i < sessions.length; i++) {
        final admitted = await waits[i];
        final expected = i % 4 >= 2 && i != 3;
        expect(admitted, expected, reason: 'round $round job $i');
        if (admitted) grants++;
        manager.complete(sessions[i]);
      }
      expect(await replacementWait, isTrue);
      manager.complete(replacement);
      expect(manager.activeSession, isNull);
    }
    expect(grants, 380);
    final finalOwner = manager.startSession('last');
    expect(await manager.acquireLocal(finalOwner), isTrue);
    manager.complete(finalOwner);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
