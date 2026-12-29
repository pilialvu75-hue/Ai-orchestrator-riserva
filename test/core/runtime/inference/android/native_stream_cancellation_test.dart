import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/android/native_stream_cancellation.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native EOS final chunk and normal StreamController.close do not cancel',
      () async {
    final flow = AndroidNativeStreamCancellation();
    final token = CancellationToken();
    var nativeCancels = 0;
    var listenerCloses = 0;
    final detach = flow.bindNative(token, () => nativeCancels++);
    final controller = StreamController<String>();
    controller.onCancel = () {
      listenerCloses++;
      flow.cancelFromListener(token);
    };
    final values = controller.stream.toList();

    flow.observeNativeEos();
    controller.add('final');
    await controller.close();
    expect(await values, ['final']);
    expect(listenerCloses, 1, reason: 'exercise normal onCancel after EOS');
    expect(nativeCancels, 0);
    expect(token.isCancelled, isFalse);
    // Even an explicit late stop after EOS must not cancel the native cache.
    token.cancel();
    expect(token.isCancelled, isTrue);
    expect(nativeCancels, 0);
    flow.finishRequest(token, detach);
    expect(token.hasActiveListeners, isFalse);
  });

  test('active subscription cancellation and explicit cancellation propagate once',
      () async {
    for (final explicit in [false, true]) {
      final flow = AndroidNativeStreamCancellation();
      final token = CancellationToken();
      var nativeCancels = 0;
      final detach = flow.bindNative(token, () => nativeCancels++);
      final controller = StreamController<String>();
      controller.onCancel = () => flow.cancelFromListener(token);
      final subscription = controller.stream.listen((_) {});
      if (explicit) token.cancel();
      await subscription.cancel();
      expect(nativeCancels, 1);
      expect(token.isCancelled, isTrue);
      await controller.close();
      flow.finishRequest(token, detach);
    }
  });

  test('error terminal close without native EOS still propagates cancellation',
      () async {
    final flow = AndroidNativeStreamCancellation();
    final token = CancellationToken();
    var nativeCancels = 0;
    final detach = flow.bindNative(token, () => nativeCancels++);
    final controller = StreamController<String>();
    controller.onCancel = () => flow.cancelFromListener(token);
    final checked = expectLater(controller.stream,
        emitsInOrder([emitsError(isA<StateError>()), emitsDone]));
    controller.addError(StateError('fixture failure'));
    await controller.close();
    await checked;
    expect(nativeCancels, 1);
    expect(token.isCancelled, isTrue);
    flow.finishRequest(token, detach);
  });

  test('cancellation before binding propagates to the acquired native handle', () {
    final flow = AndroidNativeStreamCancellation();
    final token = CancellationToken()..cancel();
    var nativeCancels = 0;
    final detach = flow.bindNative(token, () => nativeCancels++);
    expect(nativeCancels, 1);
    flow.finishRequest(token, detach);
  });

  test('detached previous request cannot cancel a later resident generation', () {
    final previous = AndroidNativeStreamCancellation();
    final previousToken = CancellationToken();
    var nativeCancels = 0;
    final detachPrevious = previous.bindNative(previousToken, () => nativeCancels++);
    previous.observeNativeEos();
    previous.finishRequest(previousToken, detachPrevious);
    expect(previousToken.isCancelled, isFalse);
    expect(previousToken.hasActiveListeners, isFalse);

    final next = AndroidNativeStreamCancellation();
    final nextToken = CancellationToken();
    final detachNext = next.bindNative(nextToken, () => nativeCancels++);
    previousToken.cancel();
    expect(nativeCancels, 0);
    expect(nextToken.isCancelled, isFalse);
    nextToken.cancel();
    expect(nativeCancels, 1);
    next.finishRequest(nextToken, detachNext);
  });

  test('failed request stops native before delayed consumer cancellation', () async {
    final flow = AndroidNativeStreamCancellation();
    final token = CancellationToken();
    var nativeCancels = 0;
    var listenerCloses = 0;
    var errors = 0;
    final detach = flow.bindNative(token, () => nativeCancels++);
    final controller = StreamController<String>();
    controller.onCancel = () {
      listenerCloses++;
      flow.cancelFromListener(token);
    };
    final subscription = controller.stream.listen((_) {},
        onError: (Object _) => errors++);
    subscription.pause();
    controller.addError(StateError('fixture failure'));
    final closed = controller.close();
    expect(listenerCloses, 0);

    // Model an action exit before a paused listener receives the terminal event.
    // The old handle must be cancelled synchronously, then the callback detached.
    flow.finishRequest(token, detach);
    expect(token.isCancelled, isTrue);
    expect(nativeCancels, 1);
    expect(token.hasActiveListeners, isFalse);

    final next = AndroidNativeStreamCancellation();
    final nextToken = CancellationToken();
    final nextDetach = next.bindNative(nextToken, () => nativeCancels++);
    subscription.resume();
    await closed;
    expect(listenerCloses, 1);
    expect(errors, 1);
    expect(nativeCancels, 1, reason: 'late consumer close is not another cancel');
    expect(nextToken.isCancelled, isFalse);
    nextToken.cancel();
    expect(nativeCancels, 2);
    next.finishRequest(nextToken, nextDetach);
  });

  test('terminal cancel callback failure still detaches and notifies other listeners',
      () {
    final flow = AndroidNativeStreamCancellation();
    final token = CancellationToken();
    var nativeCancels = 0, otherCancels = 0, detaches = 0;
    final detach = flow.bindNative(token, () {
      nativeCancels++;
      throw StateError('fixture callback failure');
    });
    token.onCancel(() => otherCancels++);
    expect(() => flow.finishRequest(token, () {
      detach();
      detaches++;
    }), throwsStateError);
    expect(nativeCancels, 1);
    expect(otherCancels, 1);
    expect(detaches, 1);
    expect(token.isCancelled, isTrue);
    expect(token.hasActiveListeners, isFalse);
  });

  test('production marks EOS only in successful polling branch before final chunk', () {
    const root = 'lib/core/runtime/inference/android/streaming/';
    final polling = File(
        '${root}android_ffi_runtime_provider_polling.part.dart').readAsStringSync();
    final eos = polling.indexOf('} else if (status == 2) {');
    final mark = polling.indexOf('flowState.nativeCancellation.observeNativeEos();');
    expect(eos, greaterThanOrEqualTo(0));
    expect(mark, greaterThan(eos));
    expect(mark, lessThan(polling.indexOf('emitFinalChunk(', eos)));
    expect(mark, lessThan(polling.indexOf('} else if (status == -99)', eos)));
    expect('observeNativeEos();'.allMatches(polling), hasLength(1));

    final streaming = File(
        '${root}android_ffi_runtime_provider_streaming.part.dart').readAsStringSync();
    expect(streaming, contains('flowState.nativeCancellation.cancelFromListener(cancellationToken);'));
    expect(streaming, contains('flowState.nativeCancellation.bindNative('));
    expect(streaming, contains('flowState.nativeCancellation.finishRequest('));
  });
}
