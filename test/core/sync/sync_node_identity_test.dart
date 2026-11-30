import 'dart:async';

import 'package:ai_orchestrator/core/sync/sync_node_identity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preserves existing legacy identity without writing', () async {
    final id = await resolveSyncNodeId(
      read: () => 'legacy-node',
      persist: (_) async => throw StateError('unexpected write'),
      reload: () async {},
      generate: () => throw StateError('unexpected generation'),
    );
    expect(id, 'legacy-node');
  });

  test('does not publish an identity until persistence is confirmed', () async {
    String? stored;
    final write = Completer<bool>();
    var published = false;
    final result = resolveSyncNodeId(
      read: () => stored,
      persist: (id) async {
        final success = await write.future;
        if (success) stored = id;
        return success;
      },
      reload: () async {},
      generate: () => 'new-node',
    ).then((value) {
      published = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(published, isFalse);
    write.complete(true);
    expect(await result, 'new-node');
    expect(stored, 'new-node');
  });

  test('failed platform write cannot publish optimistic cached identity', () async {
    String? cached;
    await expectLater(
      resolveSyncNodeId(
        read: () => cached,
        persist: (id) async {
          cached = id;
          return false;
        },
        reload: () async { cached = null; },
        generate: () => 'new-node',
      ),
      throwsStateError,
    );
    expect(cached, isNull);
  });

  test('successful write without matching readback fails closed', () async {
    await expectLater(
      resolveSyncNodeId(
        read: () => null,
        persist: (_) async => true,
        reload: () async {},
        generate: () => 'new-node',
      ),
      throwsStateError,
    );
  });
}
