import 'dart:async';

import 'package:ai_orchestrator/core/sync/crdt/hlc.dart';

import 'package:ai_orchestrator/core/sync/sync_node_identity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('new IDs are 128-bit lowercase hex and distinct in a sample', () {
    final ids = List.generate(1024, (_) => generateSyncNodeId());
    expect(ids.every((id) => RegExp(r'^[0-9a-f]{32}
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
).hasMatch(id)), isTrue);
    expect(ids.toSet().length, ids.length);
  });

  test('new identity persists across resolution and HLC serialization', () async {
    String? stored;
    Future<String> resolve() => resolveSyncNodeId(
      read: () => stored,
      persist: (id) async { stored = id; return true; },
      reload: () async {},
      generate: generateSyncNodeId,
    );
    final id = await resolve();
    expect(await resolve(), id);
    final clock = Hlc(wallMs: 42, counter: 1, nodeId: id);
    expect(Hlc.parse(clock.toString()), clock);
    final legacy = Hlc(wallMs: 42, counter: 1, nodeId: '0123456789abcdef');
    expect(Hlc.parse(legacy.toString()), legacy);
    expect(clock.compareTo(legacy), id.compareTo(legacy.nodeId));
  });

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
