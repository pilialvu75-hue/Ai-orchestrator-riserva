import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_llama_runtime.dart';
import 'package:get_it/get_it.dart';

/// Live remains strictly local. On native Windows, use the same admitted
/// resident engine that CloudRoutingBootstrap registers for ordinary Chat.
/// Resolve per turn: the lazy VoiceLoopManager may have been created before
/// the routing bootstrap. Never create a second resident engine here.
RuntimeInferenceProvider createLiveLocalRuntimeProvider(
  GetIt services, {
  required bool windowsNative,
  bool? windowsModernForTesting,
}) {
  final canonical = services<LocalRuntimeProvider>();
  if (!windowsNative) return canonical;
  return _WindowsLiveLocalRuntimeProvider(
    canonical,
    windowsModernForTesting ?? (Platform.isWindows &&
      WindowsLlamaRuntime.isModernWindows(Platform.operatingSystemVersion)),
    () => services.isRegistered<AssistantResidentLocalRuntimeProvider>()
        ? services<AssistantResidentLocalRuntimeProvider>()
        : null,
  );
}

final class _WindowsLiveLocalRuntimeProvider
    implements RuntimeInferenceProvider {
  _WindowsLiveLocalRuntimeProvider(this._canonical, this._modernWindows, this._resident);

  final LocalRuntimeProvider _canonical;
  final bool _modernWindows;
  final AssistantResidentLocalRuntimeProvider? Function() _resident;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    final resident = _resident();
    if (_modernWindows) {
      if (resident == null) {
        return Stream.value(InferenceResponse.error(
          'Live Windows: runtime moderno non ancora pronto. Riprova. Il modello resta selezionato.'));
      }
      return resident.streamWindowsLiveInference(request: request,
        cancellationToken: cancellationToken);
    }
    // Preserve the existing legacy Windows behavior; no Cloud dispatch.
    return (resident ?? _canonical).streamInference(
      request: request,
      cancellationToken: cancellationToken,
    );
  }
}
