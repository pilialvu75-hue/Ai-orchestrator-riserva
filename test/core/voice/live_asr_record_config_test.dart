import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/voice/sherpa_onnx_voice_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => SharedPreferences.setMockInitialValues({}));
  // Plain config objects only: no bindings, audio recorder, model or mic.
  final model = sherpa_onnx.OnlineModelConfig(
    transducer: sherpa_onnx.OnlineTransducerModelConfig(
      encoder: '/fixture/encoder.onnx', decoder: '/fixture/decoder.onnx',
      joiner: '/fixture/joiner.onnx',
    ),
    tokens: '/fixture/tokens.txt',
    numThreads: AppConstants.sttNumThreads,
    provider: 'cpu',
    debug: false,
    modelType: AppConstants.sttModelType,
  );

  test('standard native endpoint config is unchanged on Windows and other platforms', () {
    for (final windows in [false, true]) {
      final config = liveAsrRecognizerConfig(model: model, isWindows: windows);
      expect(config.enableEndpoint, isTrue);
      expect(config.rule1MinTrailingSilence, 2.4);
      expect(config.rule2MinTrailingSilence, 1.4);
      expect(config.rule3MinUtteranceLength, 20.0);
    }
  });

  test('explicit Windows rapid trial changes only recognized speech silence rule', () {
    final config = liveAsrRecognizerConfig(
      model: model, isWindows: true, profile: AsrEndpointProfile.windowsRapidTrial,
    );
    expect(config.enableEndpoint, isTrue);
    expect(config.rule1MinTrailingSilence, 2.4);
    expect(config.rule2MinTrailingSilence, 0.8);
    expect(config.rule3MinUtteranceLength, 20.0);
  });

  test('rapid trial is not applied on non-Windows platforms', () {
    final config = liveAsrRecognizerConfig(
      model: model, isWindows: false, profile: AsrEndpointProfile.windowsRapidTrial,
    );
    expect(config.enableEndpoint, isTrue);
    expect(config.rule1MinTrailingSilence, 2.4);
    expect(config.rule2MinTrailingSilence, 1.4);
    expect(config.rule3MinUtteranceLength, 20.0);
  });


  test('endpoint preference defaults safely for missing, unknown or invalid values', () async {
    for (final values in <Map<String,Object>>[
      {},
      {AsrEndpointPreference.key: 'unknown'},
      {AsrEndpointPreference.key: true},
    ]) {
      SharedPreferences.setMockInitialValues(values);
      final preferences = await SharedPreferences.getInstance();
      expect(AsrEndpointPreference.read(AsrEndpointPreferenceStore.fromPreferences(preferences), isWindows: true),
        AsrEndpointProfile.standard);
    }
  });

  test('Windows opt-in saves next-start profile, then standard restores default', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    // Dependency initialization captures this value once. Saving a new
    // preference never changes the already-created recognizer/profile.
    final activeAtStartup = AsrEndpointPreference.read(AsrEndpointPreferenceStore.fromPreferences(preferences), isWindows: true);
    final saved = await AsrEndpointPreference.save(
      AsrEndpointPreferenceStore.fromPreferences(preferences),
      AsrEndpointProfile.windowsRapidTrial, isWindows: true);
    expect(saved.saved, isTrue);
    expect(saved.profile, AsrEndpointProfile.windowsRapidTrial);
    expect(activeAtStartup, AsrEndpointProfile.standard);
    expect(AsrEndpointPreference.read(AsrEndpointPreferenceStore.fromPreferences(preferences), isWindows: true),
      AsrEndpointProfile.windowsRapidTrial);
    expect(AsrEndpointPreference.read(AsrEndpointPreferenceStore.fromPreferences(preferences), isWindows: false),
      AsrEndpointProfile.standard);
    await AsrEndpointPreference.save(AsrEndpointPreferenceStore.fromPreferences(preferences), AsrEndpointProfile.standard, isWindows: true);
    expect(AsrEndpointPreference.read(AsrEndpointPreferenceStore.fromPreferences(preferences), isWindows: true),
      AsrEndpointProfile.standard);
  });

  test('non-Windows cannot save rapid profile', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await expectLater(
      AsrEndpointPreference.save(AsrEndpointPreferenceStore.fromPreferences(preferences), AsrEndpointProfile.windowsRapidTrial,
        isWindows: false),
      throwsA(isA<UnsupportedError>()),
    );
    expect(preferences.containsKey(AsrEndpointPreference.key), isFalse);
  });

  for (final failure in ['false', 'throw']) {
    test('optimistic cache write $failure is reconciled to authoritative preference', () async {
      String? cache = AsrEndpointProfile.standard.name;
      final persisted = AsrEndpointProfile.standard.name;
      var reloads = 0;
      final store = AsrEndpointPreferenceStore(
        getString: (_) => cache,
        setString: (_, value) async {
          cache = value;
          if (failure == 'throw') throw StateError('fixture storage failure');
          return false;
        },
        reload: () async { reloads++; cache = persisted; },
      );
      final result = await AsrEndpointPreference.save(
        store, AsrEndpointProfile.windowsRapidTrial, isWindows: true,
      );
      expect(result.saved, isFalse);
      expect(result.profile, AsrEndpointProfile.standard);
      expect(cache, persisted);
      expect(reloads, 1);
      expect(await AsrEndpointPreference.reload(store, isWindows: true),
        AsrEndpointProfile.standard);
    });
  }

  test('reload failure leaves profile unknown on failed save and reopening', () async {
    String? cache = AsrEndpointProfile.standard.name;
    var reloadFails = true;
    final store = AsrEndpointPreferenceStore(
      getString: (_) => cache,
      setString: (_, value) async { cache = value; return false; },
      reload: () async {
        if (reloadFails) throw StateError('fixture reload failure');
        cache = AsrEndpointProfile.standard.name;
      },
    );
    final failed = await AsrEndpointPreference.save(
      store, AsrEndpointProfile.windowsRapidTrial, isWindows: true,
    );
    expect(failed.saved, isFalse);
    expect(failed.profile, isNull);
    expect(cache, AsrEndpointProfile.windowsRapidTrial.name,
      reason: 'failed reload did not reconcile optimistic cache');
    // A reopening must reload, never read that unverified cache.
    expect(await AsrEndpointPreference.reload(store, isWindows: true), isNull);
    reloadFails = false;
    expect(await AsrEndpointPreference.reload(store, isWindows: true),
      AsrEndpointProfile.standard);
  });

  for (final firstWriteSucceeds in [true, false]) {
    test('reopened selector orders reload and writes after pending save ($firstWriteSucceeds)', () async {
      String? cache = AsrEndpointProfile.standard.name;
      String? persisted = cache;
      final entered = Completer<void>();
      final release = Completer<void>();
      final events = <String>[];
      final first = AsrEndpointPreferenceStore(
        getString: (_) => cache,
        setString: (_, value) async {
          events.add('first-write-start');
          cache = value; // SharedPreferences optimistic memory cache.
          entered.complete();
          await release.future;
          if (firstWriteSucceeds) persisted = value;
          events.add('first-write-end');
          return firstWriteSucceeds;
        },
        reload: () async { events.add('first-reconcile'); cache = persisted; },
      );
      // A reopened widget creates a distinct adapter to the same preference.
      final reopened = AsrEndpointPreferenceStore(
        getString: (_) => cache,
        setString: (_, value) async {
          events.add('second-write');
          cache = persisted = value;
          return true;
        },
        reload: () async { events.add('reopened-reload'); cache = persisted; },
      );
      final firstSave = AsrEndpointPreference.save(
        first, AsrEndpointProfile.windowsRapidTrial, isWindows: true,
      );
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        final reloaded = AsrEndpointPreference.reload(reopened, isWindows: true);
        final secondSave = AsrEndpointPreference.save(
          reopened, AsrEndpointProfile.standard, isWindows: true,
        );
        await Future<void>.delayed(Duration.zero);
        expect(events, ['first-write-start']);
        release.complete();

        final initial = await firstSave.timeout(const Duration(seconds: 2));
        final afterFirst = firstWriteSucceeds
            ? AsrEndpointProfile.windowsRapidTrial : AsrEndpointProfile.standard;
        expect(initial.saved, firstWriteSucceeds);
        expect(initial.profile, afterFirst);
        expect(await reloaded.timeout(const Duration(seconds: 2)), afterFirst);
        final next = await secondSave.timeout(const Duration(seconds: 2));
        expect(next.saved, isTrue);
        expect(next.profile, AsrEndpointProfile.standard);
        expect(persisted, AsrEndpointProfile.standard.name);
        expect(events, [
          'first-write-start', 'first-write-end',
          if (!firstWriteSucceeds) 'first-reconcile',
          'reopened-reload', 'second-write',
        ]);
      } finally {
        if (!release.isCompleted) release.complete();
      }
    });
  }

  test('Android live ASR requests supported capture-side AEC and NS', () {
    final config = liveAsrRecordConfig(isAndroid: true);
    expect(config.encoder, AudioEncoder.pcm16bits);
    expect(config.sampleRate, 16000);
    expect(config.numChannels, 1);
    expect(config.echoCancel, isTrue);
    expect(config.noiseSuppress, isTrue);
  });

  test('desktop live ASR does not assume platform AEC and NS support', () {
    final config = liveAsrRecordConfig(isAndroid: false);
    expect(config.echoCancel, isFalse);
    expect(config.noiseSuppress, isFalse);
    expect(config.encoder, AudioEncoder.pcm16bits);
  });
}
