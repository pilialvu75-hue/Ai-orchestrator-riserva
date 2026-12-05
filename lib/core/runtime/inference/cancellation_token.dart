class CancellationToken {
  bool _isCancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final listeners = List<void Function()>.from(_listeners);
    _listeners.clear();
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final listener in listeners) {
      try {
        listener();
      } catch (error, stackTrace) {
        // Cancellation must reach every registered cleanup callback, even
        // when an earlier callback fails. Preserve the existing synchronous
        // error contract after all callbacks have been notified.
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  void removeOnCancel(void Function() listener) {
    _listeners.remove(listener);
  }

  void onCancel(void Function() listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }
}
