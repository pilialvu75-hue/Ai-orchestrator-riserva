import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'omni_vision_bindings.dart';

Map<String, int> processMemory() {
  try {
    final result = <String, int>{};
    for (final line in File('/proc/self/status').readAsLinesSync()) {
      if (line.startsWith('VmRSS:') || line.startsWith('VmHWM:')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        result[parts.first.replaceAll(':', '')] = int.parse(parts[1]);
      }
    }
    return result;
  } catch (_) {
    return {};
  }
}

class _Native {
  _Native(this.lib);
  final DynamicLibrary lib;
  late final init = lib.lookupFunction<Void Function(), void Function()>('llb_init_backend');
  late final create = lib.lookupFunction<
      Int64 Function(Pointer<Utf8>, Int32, Int32, Int32, Int32, Int32),
      int Function(Pointer<Utf8>, int, int, int, int, int)>('llb_create_session_ex');
  late final start = lib.lookupFunction<
      Int32 Function(Int64, Pointer<Utf8>, Int32, Float),
      int Function(int, Pointer<Utf8>, int, double)>('llb_session_start_gen');
  late final poll = lib.lookupFunction<
      Int32 Function(Int64, Pointer<Uint8>, Int32),
      int Function(int, Pointer<Uint8>, int)>('llb_session_poll_token');
  late final cancel = lib.lookupFunction<Void Function(Int64), void Function(int)>('llb_session_cancel');
  late final release = lib.lookupFunction<Void Function(Int64), void Function(int)>('llb_release_session');
  late final active = lib.lookupFunction<Int32 Function(Int64), int Function(int)>('llb_session_is_active');
  late final generating = lib.lookupFunction<Int32 Function(Int64), int Function(int)>('llb_session_is_generating');
  late final error = lib.lookupFunction<Pointer<Utf8> Function(Int64), Pointer<Utf8> Function(int)>('llb_session_last_error');

  int text(int session, String prompt, int tokens) {
    final ptr = prompt.toNativeUtf8(allocator: calloc);
    try {
      return start(session, ptr, tokens, 0);
    } finally {
      calloc.free(ptr);
    }
  }
}

/// Physical-device qualification only. One native session, CPU, context 2048.
/// The control port cancels the existing worker; it never creates another model.
Future<void> runOmniDeviceTest(Map<String, Object?> request) async {
  final out = request['out']! as SendPort;
  final model = request['model']! as String;
  final projector = request['projector']! as String;
  final prompts = Map<String, String>.from(request['prompts']! as Map);
  final report = <String, Object?>{
    'schema': 1,
    'scope': 'physical_android_native_bridge_qualification_not_production_beta',
    'model': 'LFM3-Omni-2B-Q4_K_M',
    'runtime': 'llama.cpp b11960',
    'device_os': Platform.operatingSystemVersion,
    'cpu_cores': Platform.numberOfProcessors,
    'context': 2048,
    'gpu_layers': 0,
    'started_at': DateTime.now().toUtc().toIso8601String(),
    'memory_before_kib': processMemory(),
    'system_memory_before': request['memory'],
  };
  final cases = <Map<String, Object?>>[];
  report['cases'] = cases;
  final control = ReceivePort();
  out.send({'type': 'control', 'port': control.sendPort});
  _Native? native;
  var session = 0;
  var cancelled = false;
  final subscription = control.listen((message) {
    if (message == 'cancel') {
      cancelled = true;
      if (session > 0) native?.cancel(session);
    }
  });
  void check() {
    if (cancelled) throw StateError('Test annullato');
  }
  void line(String message) => out.send({'type': 'line', 'message': message});
  try {
    final n = _Native(DynamicLibrary.open('libllama_bridge.so'));
    native = n;
    n.init();
    final vision = OmniVisionBindings.tryLoad(n.lib);
    if (vision == null) throw StateError('ABI visiva non disponibile');
    line('Caricamento del modello residente…');
    final modelPtr = model.toNativeUtf8(allocator: calloc);
    try {
      session = n.create(modelPtr, 2048, 4, 0, 128, 64);
    } finally {
      calloc.free(modelPtr);
    }
    if (session <= 0) throw StateError('Caricamento fallito: ${n.error(session).toDartString()}');
    report['memory_after_load_kib'] = processMemory();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    check();
    Future<String> answer() async {
      final buffer = calloc<Uint8>(4096);
      final output = BytesBuilder(copy: true);
      final watch = Stopwatch()..start();
      try {
        while (watch.elapsed < const Duration(seconds: 150)) {
          check();
          final status = n.poll(session, buffer, 4096);
          if (status == 1) {
            final bytes = buffer.asTypedList(4096);
            final end = bytes.indexOf(0);
            if (end < 0) throw StateError('Buffer token senza terminatore');
            output.add(bytes.sublist(0, end));
          } else if (status == 2) {
            return utf8.decode(output.takeBytes()).trim();
          } else if (status < 0) {
            throw StateError('Generazione interrotta ($status): ${n.error(session).toDartString()}');
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          // Allow control messages even when native tokens are continuously ready.
          await Future<void>.delayed(Duration.zero);
        }
        n.cancel(session);
        throw TimeoutException('Tempo di inferenza superato');
      } finally {
        calloc.free(buffer);
      }
    }
    Future<void> runCase(String name, String expected, int Function() start,
        {String category = 'native'}) async {
      check();
      final watch = Stopwatch()..start();
      line('Test: $name');
      final rc = start();
      if (rc != 0) throw StateError('Avvio $name fallito ($rc)');
      final response = await answer();
      final passed = response.toLowerCase() == expected.toLowerCase();
      cases.add({
        'case': name, 'category': category, 'expected': expected,
        'answer': response, 'pass': passed,
        'elapsed_ms': watch.elapsedMilliseconds, 'memory_kib': processMemory(),
      });
      line('$name: ${passed ? "PASS" : "FAIL"} — $response');
    }
    await runCase('arithmetic_it', '408', () => n.text(session, prompts['arithmetic_it']!, 32));
    await runCase('arithmetic_fr', '816', () => n.text(session, prompts['arithmetic_fr']!, 32),
        category: 'model_quality');
    await runCase('division_it', '102', () => n.text(session, prompts['division_it']!, 32));
    for (final entry in <String, List<int>>{'red': [255, 0, 0], 'blue': [0, 0, 255]}.entries) {
      final pixels = Uint8List(224 * 224 * 3);
      for (var i = 0; i < pixels.length; i += 3) {
        pixels.setAll(i, entry.value);
      }
      await runCase('vision_${entry.key}', entry.key, () => vision.startImage(
          sessionId: session, formattedPrompt: prompts['vision_red']!,
          projectorPath: projector, rgb: pixels, width: 224, height: 224,
          maxTokens: 32, temperature: 0));
      await runCase('text_after_${entry.key}', '408',
          () => n.text(session, prompts['arithmetic_it']!, 32));
    }
    final oversized = List.filled(10000, ' prova').join();
    final rejected = n.text(session, oversized, 32);
    cases.add({'case': 'context_guard', 'pass': rejected < 0, 'code': rejected});
    if (rejected >= 0) {
      n.cancel(session);
      throw StateError('Contesto troppo lungo non rifiutato');
    }
    check();
    final cancelStarted = n.text(session, prompts['arithmetic_it']!, 32) == 0;
    if (cancelStarted) n.cancel(session);
    cases.add({'case': 'cancel_requested', 'pass': cancelStarted});
  } catch (error) {
    report['error'] = error.toString();
    line('Errore: $error');
  } finally {
    if (session > 0 && native != null) {
      line('Rilascio del modello…');
      native.release(session);
      final released = native.active(session) == 0 && native.generating(session) == 0;
      cases.add({'case': 'release', 'pass': released});
      session = 0;
    }
    report['memory_after_release_kib'] = processMemory();
    report['cancelled'] = cancelled;
    report['completed_at'] = DateTime.now().toUtc().toIso8601String();
    report['passed'] = cases.where((c) => c['pass'] == true).length;
    report['total'] = cases.length;
    report['native_pass'] = !report.containsKey('error') &&
        cases.where((c) => c['category'] != 'model_quality').every((c) => c['pass'] == true);
    await subscription.cancel();
    control.close();
    out.send({'type': 'done', 'report': report});
  }
}
