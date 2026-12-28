import 'dart:io';
import 'package:flutter/foundation.dart';

import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/config/runtime/platform_capabilities.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';

import 'package:ai_orchestrator/core/runtime/inference/android_ffi_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_state_machine.dart';

int _providerCreateCount = 0;
bool _providerCreateInProgress = false;

/// Returns the [LocalRuntimeProvider] appropriate for the current platform.
///
/// **Android** → [AndroidFfiRuntimeProvider]
///   Uses [dart:ffi] to load [libllama_bridge.so].  Executable-process spawning is
///   not available on Android, so all local inference must go through the
///   shared-library path.
///
/// **iOS** → [IosUnavailableLocalRuntimeProvider]
///   No qualified local FFI engine or executable-process runtime yet. This
///   explicitly refuses local requests rather than attempting a desktop CLI.
///
/// **Desktop (Windows / macOS / Linux)** → [LocalRuntimeProvider]
///   Spawns the llama.cpp CLI executable via [Process.start] as before.
LocalRuntimeProvider createLocalRuntimeProvider({
  RuntimeStateMachine? runtimeStateMachine,
  bool Function()? developerModeProvider,
  AppPlatformCapabilities? capabilities,
}) {
  if (_providerCreateInProgress) {
    debugPrint(
      '[RUNTIME_INIT_RECURSION] scope=local_runtime_provider_factory.createLocalRuntimeProvider',
    );
  }
  _providerCreateInProgress = true;
  try {
    _providerCreateCount++;
    // The real iOS host is always guarded, including developer mode. The
    // optional capability is a deterministic host-injection point for tests.
    if (Platform.isIOS || capabilities?.host == AppHostPlatform.ios) {
      debugPrint('[RUNTIME_PATH] platform=ios provider=IosUnavailableLocalRuntimeProvider');
      return IosUnavailableLocalRuntimeProvider();
    }
    if (Platform.isAndroid) {
      debugPrint(
        '[RUNTIME_PATH] platform=android provider=AndroidFfiRuntimeProvider',
      );
      debugPrint(
        '[RUNTIME_PROVIDER_BRANCH] provider=AndroidFfiRuntimeProvider '
        'runtime_mode=local branch=session_api provider_path_selected=android',
      );
      final provider = AndroidFfiRuntimeProvider(
        runtimeStateMachine: runtimeStateMachine,
        developerModeProvider: developerModeProvider,
      );
      debugPrint(
        '[PROVIDER_CREATE] type=AndroidFfiRuntimeProvider hash=${provider.hashCode.toRadixString(16)} create_count=$_providerCreateCount',
      );
      return provider;
    }
    debugPrint('[RUNTIME_PATH] platform=desktop provider=LocalRuntimeProvider');
    debugPrint(
      '[RUNTIME_PROVIDER_BRANCH] provider=LocalRuntimeProvider '
      'runtime_mode=desktop branch=cli_process provider_path_selected=desktop',
    );
    final provider = LocalRuntimeProvider(
      developerModeProvider: developerModeProvider,
    );
    debugPrint(
      '[PROVIDER_CREATE] type=LocalRuntimeProvider hash=${provider.hashCode.toRadixString(16)} create_count=$_providerCreateCount',
    );
    return provider;
  } finally {
    _providerCreateInProgress = false;
  }
}

/// This adapter only reports the missing iOS local backend. It does not
/// select Cloud, change preferences, download models or invoke a provider.
/// The existing routing/consent policy still owns every Cloud decision.
final class IosUnavailableLocalRuntimeProvider extends LocalRuntimeProvider {
  static const message = 'Local runtime is not qualified on iOS. '
      'Choose Cloud explicitly in AI mode settings if you want to use an '
      'authorized online provider. Local model fallback is not available.';

  @override
  bool supportsModel(AiModel model) => false;

  @override
  bool isRuntimeVerified({String? modelPath}) => false;

  @override
  void recordVerificationSuccess({required String modelPath,
    String source = 'runtime'}) {
    clearRuntimeVerification();
  }

  @override
  Future<LocalRuntimeState> validateRuntime({AiModel? selectedModel}) async =>
      const LocalRuntimeState(
        status: LocalRuntimeStatus.runtimeUnavailable,
        message: message,
      );

  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) =>
      Future.error(UnsupportedError(message));

  @override
  TokenStream streamInference({required InferenceRequest request,
    required CancellationToken cancellationToken}) async* {
    if (cancellationToken.isCancelled) {
      yield InferenceResponse.error('Local inference cancelled.',
        state: InferenceTerminalState.cancelled);
      return;
    }
    yield InferenceResponse.error(message,
      state: InferenceTerminalState.modelUnavailable);
  }
}
