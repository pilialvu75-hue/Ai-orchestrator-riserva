import 'package:ai_orchestrator/core/diagnostics/github_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reset permits an immediate attempt and restores the initial delay', () {
    final backoff = DiagnosticsRetryBackoff();
    final now = DateTime.utc(2026, 12, 19, 15, 30);

    expect(backoff.canAttempt(now), isTrue);
    expect(backoff.recordFailure(now), 2);

    final retry = now.add(const Duration(minutes: 2));
    expect(backoff.canAttempt(retry.subtract(const Duration(seconds: 1))),
        isFalse);
    expect(backoff.canAttempt(retry), isTrue);
    expect(backoff.recordFailure(retry), 4);
    expect(backoff.canAttempt(retry), isFalse);

    backoff.reset();

    expect(backoff.canAttempt(retry), isTrue);
    expect(backoff.recordFailure(retry), 2);
  });

  test('repeated failures keep the existing one-hour maximum', () {
    final backoff = DiagnosticsRetryBackoff();
    var now = DateTime.utc(2026, 12, 19);
    for (final delay in [2, 4, 8, 16, 32, 60, 60]) {
      expect(backoff.recordFailure(now), delay);
      expect(backoff.canAttempt(now.add(Duration(minutes: delay - 1))),
          isFalse);
      now = now.add(Duration(minutes: delay));
      expect(backoff.canAttempt(now), isTrue);
    }
  });
}
