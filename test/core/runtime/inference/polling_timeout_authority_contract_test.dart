import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/runtime_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const controllerPath =
      'lib/core/runtime/inference/android/polling/'
      'android_ffi_runtime_provider_polling_controller.part.dart';

  final verificationZeroDelay = RegExp(
    r'preserveVerificationPolling\s*\?\s*Duration\.zero',
  );

  test('verification source assertion accepts LF and CRLF only for zero delay', () {
    const lf = 'preserveVerificationPolling\n                ? Duration.zero';
    final crlf = lf.replaceAll('\n', '\r\n');
    expect(verificationZeroDelay.hasMatch(lf), isTrue);
    expect(verificationZeroDelay.hasMatch(crlf), isTrue);
    expect(
      verificationZeroDelay.hasMatch(
        'preserveVerificationPolling\n ? Duration(milliseconds: 4)',
      ),
      isFalse,
    );
  });

  test('normal idle pacing bounds 30s of empty polls and wait telemetry', () {
    final pacer = AndroidFirstTokenPollingPacer();
    const deadline = Duration(seconds: 45);
    var elapsed = Duration.zero;
    var polls = 0;
    var waitLogs = 0;
    while (elapsed < const Duration(seconds: 30)) {
      polls++;
      if (pacer.shouldLogWait(elapsed)) waitLogs++;
      final delay = pacer.delayAfterEmptyPoll(deadline - elapsed);
      expect(delay, const Duration(milliseconds: 4));
      elapsed += delay;
    }
    expect(polls, 7500);
    expect(waitLogs, lessThanOrEqualTo(120));
  });

  test('empty-poll wait preserves deadline and first-available observation', () {
    final pacer = AndroidFirstTokenPollingPacer();
    const deadline = Duration(seconds: 45);
    expect(pacer.delayAfterEmptyPoll(Duration.zero), Duration.zero);
    expect(pacer.delayAfterEmptyPoll(const Duration(microseconds: -1)), Duration.zero);
    expect(pacer.delayAfterEmptyPoll(const Duration(microseconds: 400)), const Duration(microseconds: 400));
    for (final readyUs in [1, 3999, 4000, 4001, 10123, 29651000]) {
      final readyAt = Duration(microseconds: readyUs);
      var at = Duration.zero;
      while (at < readyAt) {
        at += pacer.delayAfterEmptyPoll(deadline - at);
      }
      expect(at - readyAt, lessThanOrEqualTo(const Duration(milliseconds: 4)));
    }
  });

  test('virtual idle loop observes cancellation and time-based watchdog', () {
    final pacer = AndroidFirstTokenPollingPacer();
    const deadline = Duration(seconds: 45);
    const cancelledAt = Duration(microseconds: 13123);
    var elapsed = Duration.zero;
    var polls = 0;
    while (elapsed < cancelledAt) {
      polls++;
      elapsed += pacer.delayAfterEmptyPoll(deadline - elapsed);
    }
    expect(polls, 4);
    expect(elapsed - cancelledAt, lessThanOrEqualTo(const Duration(milliseconds: 4)));

    // A soft-deadline extension remains the existing watchdog's decision.
    // The pacer receives the changed deadline and never stops generation.
    var effectiveDeadline = const Duration(microseconds: 10500);
    elapsed = Duration.zero;
    var extensions = 0;
    while (true) {
      if (elapsed >= effectiveDeadline) {
        if (extensions == 1) break;
        extensions++;
        effectiveDeadline = const Duration(microseconds: 20500);
      }
      elapsed += pacer.delayAfterEmptyPoll(effectiveDeadline - elapsed);
    }
    expect(extensions, 1);
    expect(elapsed, const Duration(microseconds: 20500));
  });

  test('idle pacing cannot decide cancellation or suppress terminal statuses', () {
    final loop = File(
      'lib/core/runtime/inference/android/streaming/'
      'android_ffi_runtime_provider_polling.part.dart',
    ).readAsStringSync();
    final explicitCancellation = loop.indexOf('if (cancellationToken.isCancelled || controller.isClosed)');
    final firstWatchdog = loop.indexOf('firstTokenWaitElapsed.inMilliseconds >');
    final idle = loop.indexOf('// STATUS 0:');
    expect(explicitCancellation, greaterThanOrEqualTo(0));
    expect(firstWatchdog, greaterThan(explicitCancellation));
    // The existing poll can use a protected binding wrapper; terminal and
    // cancelled status handlers must all precede the empty-poll delay.
    expect(idle, greaterThan(firstWatchdog));
    for (final status in ['status == 1', 'status == 2', 'status == -99', 'status == -1']) {
      expect(loop.indexOf(status), greaterThan(firstWatchdog));
      expect(loop.indexOf(status), lessThan(idle));
    }
    expect(loop.indexOf('delayAfterEmptyPoll'), greaterThan(idle));
    expect(verificationZeroDelay.hasMatch(loop), isTrue);
    expect(loop, contains('isForensicSelfTest || _inVerificationScope'));
  });

  test('idle poll count is diagnostic-only, never terminal', () {
    final file = File(controllerPath);
    expect(file.existsSync(), isTrue, reason: '$controllerPath must exist');

    final source = file.readAsStringSync();

    expect(source, contains('[POLL_IDLE_DIAGNOSTIC]'));
    expect(source, contains('terminal_authority=time_based_watchdogs'));
    expect(
      source,
      contains('bool isIdleLimitReached(int consecutiveIdlePolls)'),
    );
    expect(
      RegExp(
        r'bool isIdleLimitReached\(int consecutiveIdlePolls\)[\s\S]*?return false;',
      ).hasMatch(source),
      isTrue,
      reason:
          'A device-dependent poll count must not terminate local inference.',
    );
  });
}
