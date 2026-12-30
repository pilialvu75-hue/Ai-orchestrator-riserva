import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pilot remains first-party stock Local, not Live/Hybrid/tools or global defaults', () {
    final startup = File('lib/core/runtime/inference/android/streaming/android_ffi_runtime_provider_generation_startup.part.dart').readAsStringSync();
    final begin = startup.indexOf('final stockFourThreadArm =');
    final end = startup.indexOf('final priorWarmPrefix', begin);
    final claim = startup.substring(begin, end);
    expect(claim, contains('request.stockLocalWarmPrefix'));
    expect(claim, contains('InferenceRouteDirective.localOnly'));
    expect(claim, contains('flowState.experiment == null'));
    expect(startup, contains('stockFourThreadArm?.matchesRequest'));
    final origin = File('lib/core/runtime/inference/stock_local_chat_origin.dart').readAsStringSync();
    expect(origin, contains('AssistantWebSearchPolicy.hasInjectedContext'));
    expect(origin, contains('request.trustedDocumentWebQuery == null'));
    expect(origin, contains('request.liveResidentSessionKey == null'));
    expect(origin, contains('request.trustedCloudSourceEvidence == null'));
    expect(startup, contains('!bindings.supportsStockFourThreadPilot'));
    expect(startup, contains('!_nativeSessionSubsystem.isAdaptiveSession(nativeSessionId)'));
    expect(startup, contains('StockLocalFourThreadArm.matchesGeometry'));
  });
  test('old native symbol cannot silently use ordinary start for armed pilot', () {
    final binding = File('lib/core/runtime/inference/ffi/llama_bindings.dart').readAsStringSync();
    final guard = binding.indexOf('if (stockFourThreadPilot &&');
    final ordinary = binding.indexOf('return _sessionStartGen(', guard);
    expect(guard, greaterThan(0));
    expect(ordinary, greaterThan(guard));
    expect(binding.substring(guard, ordinary), contains('throw StateError'));
    expect(binding, contains('lib.providesSymbol'));
  });
  test('budgeted new ABI, native worker-local lifetime, legacy false', () {
    final bridge = File('native/android/llama_bridge.cpp').readAsStringSync();
    final entry = File('native/android/llama_bridge_entrypoint.cpp').readAsStringSync();
    expect(entry, contains('budgeted_start_generation(session_id, prompt, cache_scope,'));
    expect(entry, contains('max_tokens, temperature, true)'));
    expect(bridge, contains('max_tokens, temperature, false)'));
    expect(bridge.indexOf('} guard{session'), lessThan(bridge.indexOf('ScopedFourThreadPilot thread_pilot(ctx)')));
    expect(bridge, contains('llama_set_n_threads(ctx_, 6, 6)'));
    expect(bridge, contains('llama_set_n_threads(ctx_, 4, 4)'));
    expect(bridge, contains('llama_n_batch(ctx) != 64'));
  });
}
