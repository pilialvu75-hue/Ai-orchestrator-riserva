import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_android_local_memory_guide.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_local_model_menu.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_state.dart';

const _ready = AiModel(
  id: 'ready',
  displayName: 'Validated model',
  fileName: 'fixture.gguf',
  downloadUrl: '',
  version: 'test',
  sizeBytes: 8,
  description: 'fixture',
  localPath: '/fixture/ready.gguf',
  isDownloaded: true,
  validationStatus: ModelValidationStatus.validatedOk,
);

Widget _harness(ValueNotifier<ModelDownloadState> modelState,
        ValueChanged<String> onSelected, {
          Future<ResourceSample?> Function()? memorySample,
          Future<int?> Function(AiModel)? readBytes,
        }) =>
    MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: const [Locale('en')],
      locale: const Locale('en'),
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<ModelDownloadState>(
            valueListenable: modelState,
            builder: (_, state, __) => ChatLocalModelMenu(
              state: state,
              automatic: true,
              automaticValue: '__automatic_local__',
              displayName: null,
              surfaceColor: Colors.white,
              compact: true,
              onSelected: onSelected,
              memoryGuideSample: memorySample,
              memoryGuideReadBytes: readBytes,
              child: const Text('Model menu'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('actual popup opens while catalogue validation is still pending',
      (tester) async {
    final pending = Completer<ModelDownloadState>();
    final modelState = ValueNotifier<ModelDownloadState>(
        const ModelDownloadLoading());
    final chosen = <String>[];
    unawaited(pending.future.then<void>((value) {
      modelState.value = value;
    }));
    await tester.pumpWidget(_harness(modelState, chosen.add));
    // Locale delegate loads asynchronously; render the real MaterialApp first.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-local-model-selector')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    expect(pending.isCompleted, isFalse,
        reason: 'Opening must not await file/provider work.');
    expect(find.text('Automatic'), findsOneWidget);
    expect(find.text('Checking installed models… Reopen the menu when ready.'),
        findsOneWidget);
    expect(find.text('Validated model'), findsNothing);
    expect(chosen, isEmpty);

    // Completing a scan does not magically grant a stale popup a new action.
    final invalid = _ready.copyWith(
      id: 'invalid',
      displayName: 'Invalid model',
      validationStatus: ModelValidationStatus.invalidModel,
    );
    final noPath = _ready.copyWith(
      id: 'no-path',
      displayName: 'Unresolved model',
      localPath: '',
    );
    pending.complete(ModelsLoaded(models: [_ready, invalid, noPath]));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();

    expect(find.text('Validated model'), findsOneWidget);
    expect(find.text('Invalid model'), findsNothing);
    expect(find.text('Unresolved model'), findsNothing);
    await tester.tap(find.text('Validated model'));
    await tester.pumpAndSettle();
    expect(chosen, ['ready']);
    await tester.pumpWidget(const SizedBox());
    modelState.dispose();
  });

  testWidgets('catalogue failure is not misrepresented as no installed model',
      (tester) async {
    final modelState = ValueNotifier<ModelDownloadState>(
      const ModelDownloadError(message: 'synthetic'),
    );
    await tester.pumpWidget(_harness(modelState, (_) {}));
    // Locale delegate loads asynchronously; render the real MaterialApp first.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-local-model-selector')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    expect(find.text('Model check failed. Retry under Models.'), findsOneWidget);
    expect(find.text('Validated model'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    modelState.dispose();
  });

  test('Android guide measures local GGUF header and real file bytes, never nominal size', () async {
    final directory = await Directory.systemTemp.createTemp('local-memory-guide-');
    try {
      final valid = File('${directory.path}/valid.gguf');
      final invalid = File('${directory.path}/invalid.gguf');
      await valid.writeAsBytes([0x47, 0x47, 0x55, 0x46, ...List.filled(91, 0)]);
      await invalid.writeAsBytes([0, 0, 0, 0, 0]);
      expect(await readInstalledGgufBytes(_ready.copyWith(
          localPath: valid.path, sizeBytes: 123456)), 95);
      expect(await readInstalledGgufBytes(_ready.copyWith(
          localPath: invalid.path)), isNull);
      expect(await readInstalledGgufBytes(_ready.copyWith(
          localPath: '${directory.path}/missing.gguf')), isNull);
      expect(await readInstalledGgufBytes(_ready.copyWith(
          localPath: valid.path, validationStatus: ModelValidationStatus.invalidModel)), isNull);
      expect(await readInstalledGgufBytes(_ready.copyWith(
          localPath: directory.path)), isNull);
      if (!Platform.isWindows) {
        final link = Link('${directory.path}/link.gguf');
        await link.create(valid.path);
        expect(await readInstalledGgufBytes(_ready.copyWith(
            localPath: link.path)), isNull);
      }
      if (Platform.isLinux || Platform.isMacOS) {
        final fifoPath = '${directory.path}/fifo.gguf';
        final created = await Process.run('mkfifo', [fifoPath]);
        expect(created.exitCode, 0);
        // A FIFO must be rejected before attempting to open a reader.
        expect(await readInstalledGgufBytes(_ready.copyWith(
            localPath: fifoPath)).timeout(const Duration(seconds: 1)), isNull);
      }
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('Android guide uses measured bytes and fresh exact cold admission without selection', () async {
    const mib = 1024 * 1024;
    final large = _ready.copyWith(id: 'large', displayName: 'Qwen3 4B', sizeBytes: 4);
    final small = _ready.copyWith(id: 'small', displayName: 'Small local', sizeBytes: 900 * mib);
    final unreadable = _ready.copyWith(id: 'unreadable', sizeBytes: 3);
    final invalid = _ready.copyWith(id: 'invalid', validationStatus: ModelValidationStatus.invalidModel);
    final otherPlatform = _ready.copyWith(id: 'windows', platformTarget: 'windows');
    final events = <String>[];
    Future<AndroidLocalMemoryGuideReport?> measure(ResourceSample? sample) =>
        AndroidLocalMemoryGuideReport.measure(
          installed: [large, small, unreadable, invalid, otherPlatform],
          readBytes: (m) async {
            events.add(m.id);
            return switch (m.id) {
              'large' => 2382 * mib,
              'small' => 400 * mib,
              _ => null,
            };
          },
          sample: () async { events.add('sample'); return sample; },
          isCancelled: () => false,
        );
    ResourceSample reading({bool pressure = false, int total = 7600, DateTime? timestamp}) =>
        ResourceSample({'totalBytes': total * mib, 'availableBytes': 1414 * mib,
          'thresholdBytes': 390 * mib, 'lowMemory': pressure}, timestamp: timestamp);
    final report = (await measure(reading()))!;
    expect(report.availableBytes, 1414 * mib);
    expect(report.models.map((row) => row.model.id), ['small', 'large', 'unreadable']);
    expect(report.models.map((row) => row.bytes), [400 * mib, 2382 * mib, null]);
    expect(report.models.map((row) => row.estimate), [
      AndroidLocalMemoryEstimate.notRefused,
      AndroidLocalMemoryEstimate.blocked,
      AndroidLocalMemoryEstimate.unknown,
    ]);
    expect(events.last, 'sample');
    expect(events, isNot(contains('invalid')));
    expect(events, isNot(contains('windows')));
    final pressure = (await measure(reading(pressure: true)))!;
    expect(pressure.pressured, isTrue);
    expect(pressure.models.first.estimate, AndroidLocalMemoryEstimate.blocked);
    final stale = (await measure(reading(timestamp: DateTime.now().subtract(
        const Duration(seconds: 10)))))!;
    expect(stale.availableBytes, isNull);
    expect(stale.models.every((row) => row.estimate == AndroidLocalMemoryEstimate.unknown), isTrue);
    final unknown = (await measure(null))!;
    expect(unknown.availableBytes, isNull);
    expect(unknown.models.first.bytes, 400 * mib);
    expect(unknown.models.first.estimate, AndroidLocalMemoryEstimate.unknown);
    final bigger = (await measure(reading(total: 16000)))!;
    expect(bigger.availableBytes, 1414 * mib);
    expect(bigger.models.every((row) => row.estimate == AndroidLocalMemoryEstimate.unknown), isTrue);

    var cancelled = false, reads = 0, samples = 0;
    final abandoned = await AndroidLocalMemoryGuideReport.measure(
      installed: [large, small],
      readBytes: (_) async { reads++; cancelled = true; return 100; },
      sample: () async { samples++; return reading(); },
      isCancelled: () => cancelled,
    );
    expect(abandoned, isNull);
    expect(reads, 1);
    expect(samples, 0);

    // One timed-out physical read must not queue additional file opens.
    reads = 0;
    final stuck = Completer<int?>();
    final partial = (await AndroidLocalMemoryGuideReport.measure(
      installed: [large, small],
      readBytes: (_) { reads++; return stuck.future; },
      sample: () async => reading(),
      isCancelled: () => false,
    ))!;
    expect(reads, 1);
    expect(partial.totalModels, 2);
    expect(partial.models.single.bytes, isNull);
    expect(partial.models.single.estimate, AndroidLocalMemoryEstimate.unknown);
    expect(partial.fileCheckBusy, isTrue);
    final stillBusy = (await AndroidLocalMemoryGuideReport.measure(
      installed: [large, small],
      readBytes: (_) { reads++; return Future.value(400 * mib); },
      sample: () async => reading(),
      isCancelled: () => false,
    ))!;
    expect(reads, 1);
    expect(stillBusy.fileCheckBusy, isTrue);
    expect(stillBusy.models.single.bytes, isNull);
    stuck.complete(null);
    await Future<void>.delayed(Duration.zero);
    final resumed = (await AndroidLocalMemoryGuideReport.measure(
      installed: [small],
      readBytes: (_) { reads++; return Future.value(400 * mib); },
      sample: () async => reading(),
      isCancelled: () => false,
    ))!;
    expect(reads, 2);
    expect(resumed.fileCheckBusy, isFalse);
    expect(resumed.models.single.bytes, 400 * mib);
  });

  testWidgets('Android diagnostic is explicit and keeps ordinary manual selection',
      (tester) async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
    final modelState = ValueNotifier<ModelDownloadState>(
        const ModelsLoaded(models: [_ready], selectedModelId: 'ready'));
    final chosen = <String>[];
    var reads = 0, samples = 0;
    await tester.pumpWidget(_harness(modelState, chosen.add,
      readBytes: (_) async { reads++; return 2382 * 1024 * 1024; },
      memorySample: () async {
        samples++;
        return ResourceSample({'totalBytes': 7600 * 1024 * 1024,
          'availableBytes': 1414 * 1024 * 1024,
          'thresholdBytes': 390 * 1024 * 1024});
      },
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    expect(reads, 0);
    expect(samples, 0);
    expect(chosen, isEmpty);
    await tester.tap(find.byKey(const Key('chat-local-memory-guide-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('android-local-memory-guide')), findsOneWidget);
    expect(reads, 1);
    expect(samples, 1);
    expect(find.text('Available RAM at measurement: 1414 MiB'), findsOneWidget);
    expect(find.text('Validated model: 2382 MiB'), findsOneWidget);
    expect(find.text('Cold Vulkan estimate refuses this weight'), findsOneWidget);
    expect(chosen, isEmpty);
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Validated model'));
    await tester.pumpAndSettle();
    expect(chosen, ['ready']);
    expect(reads, 1);
    expect(samples, 1);
    await tester.pumpWidget(const SizedBox());
    modelState.dispose();
    } finally {
      debugDefaultTargetPlatformOverride = previous;
    }
  });

  testWidgets('reopening Android guide does not spawn another stalled file read',
      (tester) async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final stuck = Completer<int?>();
    final modelState = ValueNotifier<ModelDownloadState>(
        const ModelsLoaded(models: [_ready], selectedModelId: 'ready'));
    final chosen = <String>[];
    var reads = 0, samples = 0;
    try {
      await tester.pumpWidget(_harness(modelState, chosen.add,
        readBytes: (_) {
          reads++;
          return reads == 1 ? stuck.future : Future.value(400 * 1024 * 1024);
        },
        memorySample: () async {
          samples++;
          return ResourceSample({'totalBytes': 7600 * 1024 * 1024,
            'availableBytes': 1414 * 1024 * 1024,
            'thresholdBytes': 390 * 1024 * 1024});
        },
      ));
      await tester.pumpAndSettle();
      Future<void> openGuide() async {
        await tester.tap(find.byKey(const Key('chat-local-model-selector')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('chat-local-memory-guide-action')));
        // Do not settle an indeterminate progress spinner while I/O is pending.
        await tester.pump();
      }
      Future<void> closeGuide() async {
        await tester.tap(find.text('Dismiss'));
        await tester.pumpAndSettle();
      }
      await openGuide();
      expect(reads, 1);
      expect(samples, 0);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('A previous file check is still pending. No new file opens were started; reopen later.'), findsOneWidget);
      expect(samples, 1);
      await closeGuide();
      await openGuide();
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(samples, 2);
      expect(find.text('A previous file check is still pending. No new file opens were started; reopen later.'), findsOneWidget);
      await closeGuide();
      stuck.complete(null);
      await tester.pumpAndSettle();
      await openGuide();
      await tester.pumpAndSettle();
      expect(reads, 2);
      expect(samples, 3);
      expect(find.text('Validated model: 400 MiB'), findsOneWidget);
      expect(find.text('A previous file check is still pending. No new file opens were started; reopen later.'), findsNothing);
      expect(chosen, isEmpty);
      await closeGuide();
    } finally {
      debugDefaultTargetPlatformOverride = previous;
      if (!stuck.isCompleted) stuck.complete(null);
      await tester.pumpWidget(const SizedBox());
      modelState.dispose();
    }
  });
}
