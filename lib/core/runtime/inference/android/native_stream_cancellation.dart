import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';

/// Request-local distinction between actual cancellation and the stream's
/// normal close after a terminal native EOS. Never share across requests.
final class AndroidNativeStreamCancellation {
  bool _nativeEosObserved = false;

  bool get nativeEosObserved => _nativeEosObserved;

  /// Call only after native polling returns the successful EOS status, before
  /// exposing the final response to the consumer.
  void observeNativeEos() => _nativeEosObserved = true;

  void cancelFromListener(CancellationToken token) {
    if (!_nativeEosObserved) token.cancel();
  }

  /// While this request owns the native handle, propagate true cancellations.
  /// After EOS there is no active generation for this callback to cancel.
  /// Detach at the serialized request boundary so a late token cannot cancel
  /// a newer generation on the same resident handle.
  void Function() bindNative(
      CancellationToken token, void Function() cancelNative) {
    void forward() {
      if (!_nativeEosObserved) cancelNative();
    }

    token.onCancel(forward);
    return () => token.removeOnCancel(forward);
  }

  /// If the serialized request exits without a successful native EOS, do not
  /// rely on a consumer's possibly delayed onCancel to stop the generation.
  /// Cancellation is idempotent and reaches every listener even if one fails.
  /// Always detach before the next request can reuse the native handle.
  void finishRequest(CancellationToken token, void Function() detach) {
    try {
      if (!_nativeEosObserved) token.cancel();
    } finally {
      detach();
    }
  }
}
