import 'dart:io';
import 'dart:async';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const critical = <Object?, Object?>{
    'windowsSample': true,
    'totalBytes': 16784617472,
    'availableBytes': 13742080,
    'windowsCommitAvailableBytes': 0,
  };
  const healthy = <Object?, Object?>{
    'windowsSample': true,
    'totalBytes': 16 * 1024 * 1024 * 1024,
    'availableBytes': 4 * 1024 * 1024 * 1024,
  };

  test('preflight rejects verified system commit exhaustion before runtime startup',
      () async {
    final monitor = ResourceMonitor(sampler: () async => critical, logger: (_) {});
    addTearDown(monitor.dispose);
    final runtime = ResidentCompletionRuntime(windowsResources: monitor);
    addTearDown(runtime.close);
    await expectLater(runtime.prepare(
      executable: 'must-not-start.exe', modelPath: 'unused.gguf',
      sessionId: 'preflight', threads: 2,
    ), throwsA(isA<WindowsMemoryPressure>()));
    expect(runtime.processId, isNull);
  });

  test('verified commit exhaustion during active lease aborts once; release removes lease',
      () async {
    var data = healthy;
    var aborts = 0;
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => aborts++);
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    expect(aborts, 0);
    data = critical;
    await monitor.sample();
    await monitor.sample();
    expect(aborts, 1);
    expect(guard.check, throwsA(isA<WindowsMemoryPressure>()));
    guard.release();
    await monitor.sample();
    expect(aborts, 1);
  });

  test('owner physical RAM readings at 692 and 570 MiB do not kill a running model', () async {
    var data = healthy;
    var aborts = 0;
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => aborts++);
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    for (final bytes in [725897216, 597405696]) {
      data = {
        'windowsSample': true,
        'totalBytes': 16784617472,
        'availableBytes': bytes,
        'windowsCommitAvailableBytes': 2 * 1073741824,
      };
      final reading = await monitor.sample();
      expect(reading?.critical, isTrue);
      expect(reading?.windowsCommitExhausted, isFalse);
      guard.check();
    }
    data = {
      'windowsSample': true, 'totalBytes': 16784617472,
      'availableBytes': 597405696,
    };
    await monitor.sample();
    guard.check();
    expect(aborts, 0);
    data = {
      'windowsSample': true, 'totalBytes': 16784617472,
      'availableBytes': 4 * 1073741824,
      'windowsCommitAvailableBytes': 0,
    };
    await monitor.sample();
    expect(aborts, 1);
    expect(guard.check, throwsA(isA<WindowsMemoryPressure>()));
  });

  test('unknown and non-Windows samples cannot be mistaken for Windows pressure',
      () async {
    var data = <Object?, Object?>{};
    var aborts = 0;
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => aborts++);
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    data = {'lowMemory': true};
    await monitor.sample();
    expect(aborts, 0);
    guard.check();
  });

  test('ASUS CPU cold-load budget rejects 2 GiB model at 3.5 GiB free', () async {
    const gib = 1024 * 1024 * 1024;
    var data = <Object?, Object?>{
      'windowsSample': true,
      'totalBytes': 16 * gib,
      'availableBytes': 3584 * 1024 * 1024,
      'windowsCommitAvailableBytes': 8 * gib,
    };
    var aborts = 0;
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => aborts++);
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    await expectLater(guard.admitCpuColdLoad(2 * gib),
        throwsA(isA<WindowsMemoryPressure>().having(
          (e) => e.reason, 'reason', WindowsMemoryPressureReason.cpuAdmission)));
    expect(aborts, 0, reason: 'Cold load is deferred before a process can start');
    data = {...data, 'availableBytes': 6 * gib};
    await guard.admitCpuColdLoad(2 * gib);
    expect(aborts, 0);
    data = {...data, 'availableBytes': 1073741824};
    await monitor.sample();
    guard.check();
    data = {...data, 'availableBytes': 79 * 1024 * 1024};
    await monitor.sample();
    await monitor.sample();
    expect(aborts, 1);
    expect(guard.check, throwsA(isA<WindowsMemoryPressure>().having(
        (e) => e.reason, 'reason', WindowsMemoryPressureReason.cpuCritical)));
  });

  test('GPU route is not aborted at 79 MiB or 1069 MiB physical RAM alone', () async {
    var data = healthy;
    var aborts = 0;
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => aborts++);
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    for (final mib in [1069, 79]) {
      data = {...data, 'availableBytes': mib * 1024 * 1024,
        'windowsCommitAvailableBytes': 2 * 1073741824};
      await monitor.sample();
      guard.check();
    }
    expect(aborts, 0);
  });

  test('unknown Windows cold CPU memory cannot authorize a load', () async {
    final monitor = ResourceMonitor(sampler: () async => null, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => fail('No owned process'));
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    await expectLater(guard.admitCpuColdLoad(2 * 1073741824),
      throwsA(isA<WindowsMemoryPressure>().having(
        (e) => e.reason, 'reason', WindowsMemoryPressureReason.cpuAdmission)));
  });

  test('strict Live cold CPU requires fresh valid physical RAM and known commit', () async {
    const gib = 1024 * 1024 * 1024;
    var data = <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 * gib,
      'availableBytes': 8 * gib, 'windowsCommitAvailableBytes': 8 * gib,
    };
    var samples = 0;
    final monitor = ResourceMonitor(sampler: () async { samples++; return data; },
      logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => fail('no process was started'));
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    final previous = samples;
    for (final invalid in <Map<Object?, Object?>>[
      {'windowsSample': true, 'availableBytes': 8 * gib, 'totalBytes': 16 * gib},
      {'windowsSample': true, 'availableBytes': 8 * gib, 'windowsCommitAvailableBytes': 8 * gib},
      {'windowsSample': true, 'availableBytes': 18 * gib, 'totalBytes': 16 * gib,
        'windowsCommitAvailableBytes': 8 * gib},
      {'windowsSample': true, 'availableBytes': 1 * gib, 'totalBytes': 16 * gib,
        'windowsCommitAvailableBytes': 8 * gib},
      {'windowsSample': true, 'availableBytes': 8 * gib, 'totalBytes': 16 * gib,
        'windowsCommitAvailableBytes': 1},
      {'windowsSample': true, 'availableBytes': 8 * gib, 'totalBytes': 16 * gib,
        'windowsCommitAvailableBytes': (4352 << 20) - 1},
    ]) {
      data = invalid;
      await expectLater(guard.admitCpuColdLoad(2 * gib, requireFreshCommit: true),
        throwsA(isA<WindowsMemoryPressure>().having(
          (e) => e.reason, 'reason', WindowsMemoryPressureReason.liveCpuAdmission)));
    }
    expect(samples, greaterThanOrEqualTo(previous + 6));
    data = {'windowsSample': true, 'availableBytes': 8 * gib,
      'totalBytes': 16 * gib, 'windowsCommitAvailableBytes': 4352 << 20};
    // Exact normal budget: 2 GiB weights + 1/8 overhead + 2 GiB reserve.
    await guard.admitCpuColdLoad(2 * gib, requireFreshCommit: true);
  });

  test('strict Live warm CPU requires fresh reserve without charging weights twice', () async {
    const gib = 1024 * 1024 * 1024;
    var data = <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 * gib,
      'availableBytes': 8 * gib, 'windowsCommitAvailableBytes': 8 * gib,
    };
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => fail('no process fixture'));
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    await guard.admitCpuColdLoad(2 * gib, requireFreshCommit: true);
    for (final invalid in <Map<Object?, Object?>>[
      {'windowsSample': true, 'totalBytes': 16 * gib, 'availableBytes': 8 * gib},
      {'windowsSample': true, 'totalBytes': 16 * gib, 'availableBytes': 8 * gib,
        'windowsCommitAvailableBytes': 1},
      {'windowsSample': true, 'totalBytes': 16 * gib, 'availableBytes': 8 * gib,
        'windowsCommitAvailableBytes': (2 * gib) - 1},
      {'windowsSample': true, 'totalBytes': 16 * gib, 'availableBytes': (2 * gib) - 1,
        'windowsCommitAvailableBytes': 8 * gib},
      {'windowsSample': true, 'totalBytes': 16 * gib, 'availableBytes': 18 * gib,
        'windowsCommitAvailableBytes': 8 * gib},
      {'windowsSample': true, 'availableBytes': 8 * gib,
        'windowsCommitAvailableBytes': 8 * gib},
    ]) {
      data = invalid;
      await expectLater(guard.admitLiveCpuWarm(),
        throwsA(isA<WindowsMemoryPressure>().having(
          (e) => e.reason, 'reason', WindowsMemoryPressureReason.liveCpuAdmission)));
    }
    data = {'windowsSample': true, 'totalBytes': 16 * gib,
      'availableBytes': 2 * gib, 'windowsCommitAvailableBytes': 2 * gib};
    // Resident weights already charged. Exact existing 2 GiB reserve is
    // sufficient for warm admission, while cold admission would reject.
    await guard.admitLiveCpuWarm();
    await expectLater(guard.admitCpuColdLoad(2 * gib, requireFreshCommit: true),
      throwsA(isA<WindowsMemoryPressure>()));
  });

  testWidgets('strict Live warm CPU never adopts late timed-out physical bytes', (tester) async {
    final late = Completer<Map<Object?, Object?>?>();
    var samplingLate = false;
    final initial = <Object?, Object?>{'windowsSample': true,
      'totalBytes': 16 << 30, 'availableBytes': 8 << 30,
      'windowsCommitAvailableBytes': 8 << 30};
    final monitor = ResourceMonitor(sampler: () async =>
      samplingLate ? await late.future : initial, logger: (_) {});
    final guard = WindowsMemoryGuard(monitor, abort: () => fail('no process fixture'));
    addTearDown(() { guard.release(); monitor.dispose(); });
    await guard.start();
    samplingLate = true;
    final old = monitor.sample();
    await tester.pump(const Duration(seconds: 1));
    expect(await old, isNull);
    final refusal = expectLater(guard.admitLiveCpuWarm(),
      throwsA(isA<WindowsMemoryPressure>().having(
        (e) => e.reason, 'reason', WindowsMemoryPressureReason.liveCpuAdmission)));
    late.complete(initial);
    await tester.pump();
    await refusal;
    expect(monitor.latest, isNull);
    guard.release(); // cancel the sampling timer before the widget fake clock exits
  });

  test('strict Live real resident entry refuses missing commit before process launch', () async {
    final dir = await Directory.systemTemp.createTemp('live-cpu-admission-test');
    addTearDown(() => dir.delete(recursive: true));
    final model = await File('${dir.path}/fixture.gguf').writeAsBytes([71, 71, 85, 70]);
    final monitor = ResourceMonitor(sampler: () async => <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 << 30,
      'availableBytes': 8 << 30,
    }, logger: (_) {});
    addTearDown(monitor.dispose);
    final runtime = ResidentCompletionRuntime(windowsResources: monitor);
    addTearDown(runtime.close);
    await expectLater(runtime.generate(
      executable: 'must-not-start.exe', modelPath: model.path,
      sessionId: 'live-preflight', prompt: 'fixture', maxTokens: 2,
      temperature: 0, topP: 1, repeatPenalty: 1, threads: 2,
      cancellation: CancellationToken(), requireFreshCpuAdmission: true,
    ).toList(), throwsA(isA<WindowsMemoryPressure>().having(
      (e) => e.reason, 'reason', WindowsMemoryPressureReason.liveCpuAdmission)));
    expect(runtime.processId, isNull);
  });

  test('real resident entry defers CPU before executing the engine', () async {
    final dir = await Directory.systemTemp.createTemp('cpu-admission-test');
    addTearDown(() => dir.delete(recursive: true));
    final model = await File('${dir.path}/fixture.gguf').writeAsBytes([71, 71, 85, 70]);
    final monitor = ResourceMonitor(sampler: () async => <Object?, Object?>{
      'windowsSample': true,
      'totalBytes': 16 * 1073741824,
      'availableBytes': 1073741824,
      'windowsCommitAvailableBytes': 8 * 1073741824,
    }, logger: (_) {});
    addTearDown(monitor.dispose);
    final runtime = ResidentCompletionRuntime(windowsResources: monitor);
    addTearDown(runtime.close);
    await expectLater(runtime.prepare(
      executable: 'must-not-start.exe', modelPath: model.path,
      sessionId: 'preflight-cpu', threads: 2,
    ), throwsA(isA<WindowsMemoryPressure>().having(
          (e) => e.reason, 'reason', WindowsMemoryPressureReason.cpuAdmission)));
    expect(runtime.processId, isNull);
  });
}
