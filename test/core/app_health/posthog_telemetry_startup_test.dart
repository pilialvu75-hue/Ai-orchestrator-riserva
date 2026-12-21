import 'dart:async';

import 'package:ai_orchestrator/core/app_health/services/posthog_telemetry_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('Android caller is ready before optional SDK setup finishes', () async {
    final sdkSetup = Completer<void>();
    final application = PostHogTelemetryService.create(
      projectToken: 'fixture-only',
      waitForSetup: false,
      setupForTesting: (_) => sdkSetup.future,
    );
    final service = await application.timeout(const Duration(seconds: 1));
    expect(service.remoteEnabled, isFalse);
    service.logEvent('app_bootstrap_ready');
    sdkSetup.complete();
    await Future<void>.delayed(Duration.zero);
    expect(service.remoteEnabled, isTrue);
  });

  test('Android remote setup failure keeps a usable local service', () async {
    final sdkSetup = Completer<void>();
    final service = await PostHogTelemetryService.create(
      projectToken: 'fixture-only',
      waitForSetup: false,
      setupForTesting: (_) => sdkSetup.future,
    );
    sdkSetup.completeError(StateError('fixture setup failure'));
    await Future<void>.delayed(Duration.zero);
    expect(service.remoteEnabled, isFalse);
    service.logEvent('app_bootstrap_ready');
  });

  test('disabled telemetry never invokes setup', () async {
    var setupCalls = 0;
    final service = await PostHogTelemetryService.create(
      projectToken: 'fixture-only',
      enabled: false,
      waitForSetup: false,
      setupForTesting: (_) async {
        setupCalls++;
      },
    );
    expect(service.remoteEnabled, isFalse);
    expect(setupCalls, 0);
  });
}
