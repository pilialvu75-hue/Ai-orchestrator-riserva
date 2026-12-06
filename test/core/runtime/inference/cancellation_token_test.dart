import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('notifies every listener even if an earlier callback throws', () {
    final token = CancellationToken();
    final calls = <int>[];
    final failure = StateError('first callback failed');
    token.onCancel(() {
      calls.add(1);
      throw failure;
    });
    token.onCancel(() {
      calls.add(2);
      throw StateError('second callback failed');
    });
    token.onCancel(() => calls.add(3));

    expect(token.cancel, throwsA(same(failure)));
    expect(token.isCancelled, isTrue);
    expect(calls, [1, 2, 3]);
    token.cancel();
    expect(calls, [1, 2, 3]);
    token.onCancel(() => calls.add(4));
    expect(calls, [1, 2, 3, 4]);
  });

  test('normal cancellation is synchronous and idempotent', () {
    final token = CancellationToken();
    final calls = <String>[];
    token.onCancel(() {
      expect(token.isCancelled, isTrue);
      calls.add('first');
      token.cancel();
    });
    token.onCancel(() => calls.add('second'));

    token.cancel();
    token.cancel();
    expect(calls, ['first', 'second']);
  });

  test('late listener retains synchronous error behavior', () {
    final token = CancellationToken()..cancel();
    final failure = StateError('late callback failed');
    expect(() => token.onCancel(() => throw failure), throwsA(same(failure)));
  });
}
