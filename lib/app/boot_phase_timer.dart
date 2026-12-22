/// Measure without changing readiness, failure semantics or exposing payloads.
Future<T> timeBootPhase<T>(String phase, Future<T> Function() task,
    {required void Function(String) emit}) async {
  final timer = Stopwatch()..start();
  var outcome = 'error';
  try {
    final result = await task();
    outcome = 'ok';
    return result;
  } finally {
    timer.stop();
    try {
      emit('[BOOT_PHASE] phase=$phase elapsed_ms=${timer.elapsedMilliseconds} outcome=$outcome');
    } catch (_) {
      // An unavailable diagnostics sink must not block or mask the bootstrap.
    }
  }
}
