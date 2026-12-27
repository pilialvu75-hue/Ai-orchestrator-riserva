import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:get_it/get_it.dart';

/// Live remains strictly local. On native Windows, use the same admitted
/// resident engine that CloudRoutingBootstrap registers for ordinary Chat.
/// Resolve per turn: the lazy VoiceLoopManager may have been created before
/// the routing bootstrap. Never create a second resident engine here.
RuntimeInferenceProvider createLiveLocalRuntimeProvider(
  GetIt services, {
  required bool windowsNative,
}) {
  final canonical = services<LocalRuntimeProvider>();
  if (!windowsNative) return canonical;
  return _WindowsLiveLocalRuntimeProvider(
    canonical,
    () => services.isRegistered<AssistantResidentLocalRuntimeProvider>()
        ? services<AssistantResidentLocalRuntimeProvider>()
        : null,
  );
}

final class _WindowsLiveLocalRuntimeProvider
    implements RuntimeInferenceProvider {
  _WindowsLiveLocalRuntimeProvider(this._canonical, this._resident);

  final LocalRuntimeProvider _canonical;
  final AssistantResidentLocalRuntimeProvider? Function() _resident;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    // Bootstrap absence preserves existing local behavior. Once registered,
    // the shared provider owns its existing model/memory/backend policies,
    // cancellation, busy handling and guarded recovery. Never retry a failed
    // resident turn here and never dispatch a cloud request.
    return (_resident() ?? _canonical).streamInference(
      request: request,
      cancellationToken: cancellationToken,
    );
  }
}
