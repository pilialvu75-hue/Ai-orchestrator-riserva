import 'dart:collection';

import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/ai/entities/ai_response.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/error/exceptions.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_provider_catalog.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_preferences.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_task_class.dart';
import 'package:ai_orchestrator/core/runtime/inference/conversation_context_limits.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/nvidia_nim_large_models.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_consent_denied.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_transport_unavailable.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_native_request_projection.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';

enum CloudProviderOperationalState {
  ready,
  authRequired,
  policyBlocked,
  rateLimited,
  quotaExhausted,
  temporarilyUnavailable,
  error,
}

class CloudProviderStatusSnapshot {
  const CloudProviderStatusSnapshot({
    required this.providerId,
    required this.state,
    required this.modelId,
    required this.totalRequests,
    required this.failedRequests,
    this.lastError,
    this.retryAt,
    this.averageLatencyMs,
  });

  final String providerId;
  final CloudProviderOperationalState state;
  final String modelId;
  final int totalRequests;
  final int failedRequests;
  final String? lastError;
  final DateTime? retryAt;
  final double? averageLatencyMs;

  double get successRate {
    if (totalRequests <= 0) return 1.0;
    return ((totalRequests - failedRequests) / totalRequests)
        .clamp(0.0, 1.0)
        .toDouble();
  }
}

/// Injected only for a consent-protected runtime instance. The selected
/// request is projected to exactly what the native HTTP sender serializes.
/// Source evidence MUST be independently verified by the callback.
typedef HybridCloudConsentGatedQuery = Future<AiResponse> Function(
  InferenceRequest runtimeRequest,
  AiRequest exactNativeRequest,
  CancellationToken cancellationToken,
);

class CloudRuntimeProvider implements RuntimeInferenceProvider {
  static const int _maxContextTurns =
      ConversationContextLimits.safeCrossRuntimeTurns;
  static const int _maxCacheEntries = 40;
  static const Duration _rateLimitBackoff = Duration(minutes: 2);
  static const Duration _quotaBackoff = Duration(minutes: 15);
  static const Duration _authBackoff = Duration(minutes: 2);
  static const Duration _temporaryFailureBackoff = Duration(seconds: 20);

  CloudRuntimeProvider({
    required Future<AiResponse> Function(String provider, AiRequest request)
        sendQuery,
    required List<String> Function() supportedProviders,
    required bool Function(String provider) isProviderAvailable,
    required String Function([String? providerName]) providerDisplayName,
    String? Function(String provider)? modelForProvider,
    String? Function()? preferredProvider,
    bool Function(String provider)? automaticUseAllowed,
    bool Function(String provider, CloudTaskClass task)? automaticUseAllowedForTask,
    this.consentGated = false,
    HybridCloudConsentGatedQuery? consentGatedSend,
    DateTime Function()? now,
  })  : _now = now ?? DateTime.now,
        _sendQuery = sendQuery,
        _consentGatedSend = consentGatedSend,
        _supportedProviders = supportedProviders,
        _isProviderAvailable = isProviderAvailable,
        _providerDisplayName = providerDisplayName,
        _modelForProvider = modelForProvider ??
            CloudRuntimePreferences.instance.modelForProvider,
        _preferredProvider = preferredProvider ??
            (() => CloudRuntimePreferences.instance.preferredProvider),
        _automaticUseAllowed = automaticUseAllowed ??
            CloudRuntimePreferences.instance.automaticUseAllowed,
        _automaticUseAllowedForTask = automaticUseAllowedForTask ??
            (automaticUseAllowed != null
                ? ((provider, _) => automaticUseAllowed(provider))
                : CloudRuntimePreferences.instance.automaticUseAllowedForTask);

  /// Opt-in only: disable response caching for consent-reviewed requests.
  /// The production Cloud path is unchanged until full Chat UI integration.
  final bool consentGated;
  /// Never fall back to the ordinary Cloud callback in consent-gated mode.
  final HybridCloudConsentGatedQuery? _consentGatedSend;

  static const String fullyLocalNotice =
      'Cloud AI unavailable — running fully local mode.';

  static const String automaticPolicyBlockedNotice =
      'Automatic Cloud selection is blocked by the spending policy. '
      'Choose a provider manually or change Cloud spending in Settings > AI mode.';

  /// Wall clock for provider retry gates. Injected only by tests.
  /// Production always uses the current local time.
  final DateTime Function() _now;

  final Future<AiResponse> Function(String provider, AiRequest request)
      _sendQuery;
  final List<String> Function() _supportedProviders;
  final bool Function(String provider) _isProviderAvailable;
  final String Function([String? providerName]) _providerDisplayName;
  final String? Function(String provider) _modelForProvider;
  final String? Function() _preferredProvider;
  final bool Function(String provider) _automaticUseAllowed;
  final bool Function(String provider, CloudTaskClass task)
      _automaticUseAllowedForTask;

  final Map<String, _ProviderHealth> _providerHealth = <String, _ProviderHealth>{};
  final LinkedHashMap<String, _CachedCloudResponse> _responseCache =
      LinkedHashMap<String, _CachedCloudResponse>();
  String? _pendingLocalFallbackNotice;

  /// Conservative automatic Cloud availability for legacy/local-first callers.
  ///
  /// Callers without a concrete request must never infer that a provider which
  /// is authorized only for coding/reasoning can also serve ordinary chat.
  /// Request-specific routing must use [canInferFor].
  bool get canInfer => _supportedProviders().any(
        (provider) => _isProviderReady(
          provider,
          task: CloudTaskClass.general,
          enforceAutomaticPolicy: true,
        ),
      );

  bool get areAllProvidersUnavailable => !canInfer;

  List<CloudProviderStatusSnapshot> get providerStatuses =>
      _supportedProviders().map(_statusFor).toList(growable: false);

  /// Request-specific availability.
  ///
  /// A manually pinned direct-Cloud provider is an explicit user choice and
  /// therefore bypasses the *automatic* spending gate for that exact provider.
  /// Any permitted fallback remains subject to automatic policy. Direct Cloud
  /// AUTO and Hybrid routing remain governed by the task-aware gate. Authentication,
  /// quota, rate-limit and health gates always apply.
  bool canInferFor(InferenceRequest request) {
    final manualCloudProvider = _manualCloudProvider(request);
    final signal = _taskSignal(request);
    final order = _providerOrder(
      signal,
      pinnedProvider: request.cloudProviderId,
      allowFailover: request.allowCloudProviderFailover,
      enforceAutomaticPolicy: true,
      manualCloudProvider: manualCloudProvider,
    );
    return order.any(
      (provider) => _isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy: provider != manualCloudProvider,
      ),
    );
  }

  /// Recommendation API used by Hybrid orchestration.
  ///
  /// This does not execute anything. Hannibal can ask for the current best
  /// candidate and then bind that provider into [InferenceRequest].
  String? recommendProviderFor(
    InferenceRequest request, {
    bool enforceAutomaticPolicy = true,
  }) {
    final signal = _taskSignal(request);
    final order = _providerOrder(
      signal,
      pinnedProvider: request.cloudProviderId,
      allowFailover: request.allowCloudProviderFailover,
      enforceAutomaticPolicy: enforceAutomaticPolicy,
    );

    for (final provider in order) {
      if (_isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy: enforceAutomaticPolicy,
      )) {
        return provider;
      }
    }
    return null;
  }

  String? consumeRuntimeNotice() {
    final notice = _pendingLocalFallbackNotice;
    _pendingLocalFallbackNotice = null;
    return notice;
  }

  bool shouldFallBackToLocal(String? message) {
    if (message == null || message == fullyLocalNotice) return false;
    final normalized = message.toLowerCase();
    return normalized.contains('not configured') ||
        normalized.contains('authentication failed') ||
        normalized.contains('verify your api key') ||
        normalized.contains('rate limit') ||
        normalized.contains('quota') ||
        normalized.contains('all providers unavailable') ||
        normalized.contains('providers are unavailable') ||
        normalized.contains('temporarily unavailable') ||
        normalized.contains('network unavailable');
  }

  bool shouldPreferCloudFor(InferenceRequest request) {
    final signal = _taskSignal(request);
    return signal == CloudTaskClass.coding ||
        signal == CloudTaskClass.reasoning;
  }

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    if (cancellationToken.isCancelled) {
      yield InferenceResponse.error(
        'Inference cancelled.',
        state: InferenceTerminalState.cancelled,
      );
      return;
    }

    // Consent-mode Cloud requests fail closed if the trusted bridge is absent.
    // The normal sendQuery callback must NEVER be reached via this path.
    if (consentGated && _consentGatedSend == null) {
      yield InferenceResponse.error(
        'Cloud disclosure is unavailable: consent bridge not configured.',
      );
      return;
    }

    final optimized = _optimizeRequest(request);
    final signal = _taskSignal(optimized);
    final directCloud = _isDirectCloudRequest(optimized);
    final manualCloudProvider = _manualCloudProvider(optimized);
    final providerOrder = _providerOrder(
      signal,
      pinnedProvider: optimized.cloudProviderId,
      allowFailover: optimized.allowCloudProviderFailover,
      enforceAutomaticPolicy: true,
      manualCloudProvider: manualCloudProvider,
    );

    final hasReadyProvider = providerOrder.any(
      (provider) => _isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy: provider != manualCloudProvider,
      ),
    );

    if (!hasReadyProvider) {
      final message = _noReadyProviderMessage(
        providerOrder,
        task: signal,
        directCloud: directCloud,
        manualCloudProvider: manualCloudProvider,
        allowFailover: optimized.allowCloudProviderFailover,
      );
      _pendingLocalFallbackNotice = message;
      yield InferenceResponse.error(
        message,
        state: InferenceTerminalState.modelUnavailable,
        providerId: optimized.cloudProviderId,
      );
      return;
    }

    final cacheKey = _cacheKey(providerOrder, optimized, signal);
    final cached = consentGated ? null : _responseCache[cacheKey];
    if (cached != null &&
        providerOrder.contains(cached.providerId) &&
        (manualCloudProvider == null ||
            cached.providerId == manualCloudProvider ||
            !_isProviderReady(
              manualCloudProvider,
              task: signal,
              enforceAutomaticPolicy: false,
            )) &&
        _isProviderReady(
          cached.providerId,
          task: signal,
          enforceAutomaticPolicy: cached.providerId != manualCloudProvider,
        )) {
      yield InferenceResponse.finalChunk(
        text: cached.response.text,
        tokensGenerated: cached.response.tokensUsed,
        model: cached.response.model,
        providerId: cached.providerId,
      );
      return;
    }

    String? lastError;
    String? lastProvider;
    InferenceErrorCode? lastFailureCode;

    for (final provider in providerOrder) {
      if (!_isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy: provider != manualCloudProvider,
      )) {
        continue;
      }

      lastProvider = provider;

      if (cancellationToken.isCancelled) {
        yield InferenceResponse.error(
          'Inference cancelled.',
          state: InferenceTerminalState.cancelled,
          providerId: provider,
        );
        return;
      }

      // The provider notice arrives before the request so the UI can display
      // the active Cloud executor while the response is being generated.
      yield InferenceResponse.notice(
        'cloud_provider:$provider',
        providerId: provider,
      );

      // A stream subscriber can change policy or remove a provider while
      // consuming the notice. Recheck at the actual dispatch boundary.
      if (cancellationToken.isCancelled) {
        yield InferenceResponse.error(
          'Inference cancelled.',
          state: InferenceTerminalState.cancelled,
          providerId: provider,
        );
        return;
      }
      if (!_supportedProviders().contains(provider) ||
          !_isProviderReady(
            provider,
            task: signal,
            enforceAutomaticPolicy: provider != manualCloudProvider,
          )) {
        continue;
      }

      final stopwatch = Stopwatch()..start();
      var dispatched = false;
      try {
        final selectedModel = _requestModel(provider, optimized);
        final nativeSource = AiRequest(
            prompt: optimized.prompt.trim(),
            systemPrompt: optimized.systemPrompt,
            messages: _toAiMessages(optimized.context),
            maxTokens: optimized.maxTokens,
            temperature: optimized.temperature,
            modelId: selectedModel,
            providerId: provider,
            taskType: signal.name,
            metadata: <String, dynamic>{
              'sessionId': optimized.sessionId,
              if (optimized.requestId != null)
                'requestId': optimized.requestId,
              if (optimized.projectId != null)
                'projectId': optimized.projectId,
              if (optimized.taskId != null)
                'taskId': optimized.taskId,
              if (optimized.executionId != null)
                'executionId': optimized.executionId,
              if (optimized.attemptId != null)
                'attemptId': optimized.attemptId,
              if (optimized.checkpointId != null)
                'checkpointId': optimized.checkpointId,
            },
          );
        dispatched = true;
        final response = consentGated
            ? await _consentGatedSend!(
                // Send the original runtime request. A trusted source
                // assembler must detect dropped/deduplicated history.
                request,
                HybridCloudNativeRequestProjection.project(nativeSource),
                cancellationToken,
              )
            : await _sendQuery(provider, nativeSource);
        stopwatch.stop();

        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error(
            'Inference cancelled.',
            state: InferenceTerminalState.cancelled,
            providerId: provider,
          );
          return;
        }

        _markSuccess(provider, stopwatch.elapsedMilliseconds);
        if (!consentGated) {
          _putCache(cacheKey, _CachedCloudResponse(
            response: response, providerId: provider,
          ));
        }
        yield InferenceResponse.finalChunk(
          text: response.text,
          tokensGenerated: response.tokensUsed,
          model: response.model,
          providerId: provider,
        );
        return;
      } on HybridCloudConsentDenied {
        stopwatch.stop();
        // Cancellation must not look like a refusal eligible for LOCAL restart.
        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error('Inference cancelled.',
            state: InferenceTerminalState.cancelled, providerId: provider);
          return;
        }
        // Refusal ends this dispatch. NEVER try another provider.
        yield InferenceResponse.error(
          'Cloud disclosure was not approved.',
          providerId: provider,
          errorCode: InferenceErrorCode.cloudConsentDenied,
        );
        return;
      } on HybridCloudTransportUnavailable catch (error) {
        stopwatch.stop();
        // Only the reviewed native HTTP transport raised this typed cause.
        // Update provider health for an offline-friendly HYBRID decision on
        // later requests, without disclosing the request or retrying Cloud.
        _markFailure(provider, error,
            'Approved Cloud connection unavailable.',
            stopwatch.elapsedMilliseconds);
        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error(
            'Inference cancelled.',
            state: InferenceTerminalState.cancelled,
            providerId: provider,
          );
        } else {
          yield InferenceResponse.error(
            'Approved Cloud connection unavailable.',
            providerId: provider,
            errorCode: InferenceErrorCode.cloudTransportUnavailable,
          );
        }
        return;
      } catch (error) {
        stopwatch.stop();
        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error('Inference cancelled.',
            state: InferenceTerminalState.cancelled, providerId: provider);
          return;
        }
        // Only a typed HTTP response from the approved destination proves
        // a protected provider failure; unknown review/preflight errors do not.
        final approvedHttp = consentGated && error is CloudHttpException &&
            error.provider == provider &&
            error.statusCode >= 400 && error.statusCode <= 599;
        Object classified = error;
        if (approvedHttp && error is CloudHttpException) {
          final kind = switch (error.statusCode) {
            401 || 403 => CloudFailureKind.authentication,
            402 => CloudFailureKind.quota,
            429 => CloudFailureKind.rateLimit,
            408 => CloudFailureKind.timeout,
            400 => CloudFailureKind.other,
            _ => CloudFailureKind.providerUnavailable,
          };
          classified = CloudFailure('Approved Cloud provider request failed.',
            kind: kind, statusCode: error.statusCode,
            retryAfter: error.retryAfter);
        }
        final mapped = consentGated && !approvedHttp
            ? 'Approved Cloud request could not be completed.'
            : _mapError(classified, provider);
        _markFailure(provider, classified, mapped, stopwatch.elapsedMilliseconds);
        lastError = mapped;
        lastFailureCode = approvedHttp || (!consentGated && dispatched)
            ? InferenceErrorCode.cloudProviderUnavailable : null;

        // A consented destination cannot be silently switched after HTTP
        // failure, quota error or a late network exception.
        if (consentGated || !optimized.allowCloudProviderFailover) {
          break;
        }
      }
    }

    final anyReadyAfterFailure = providerOrder.any(
      (provider) => _isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy: provider != manualCloudProvider,
      ),
    );

    if (!anyReadyAfterFailure) {
      final message = lastError ??
          (directCloud
              ? 'Cloud AI providers are unavailable. '
                  'Check provider status in Settings > AI mode.'
              : fullyLocalNotice);
      _pendingLocalFallbackNotice = message;
      yield InferenceResponse.error(
        message,
        state: InferenceTerminalState.modelUnavailable,
        providerId: lastProvider,
        errorCode: lastFailureCode,
      );
      return;
    }

    final message = lastError ?? 'Cloud AI request failed.';
    _pendingLocalFallbackNotice = message;
    yield InferenceResponse.error(
      message,
      providerId: lastProvider,
      errorCode: lastFailureCode,
    );
  }

  /// Cloud optimization is deliberately loss-minimizing. It removes empty,
  /// excluded and exact duplicate turns and bounds only very old history. It
  /// never serializes conversation history into the current user prompt.
  InferenceRequest _optimizeRequest(InferenceRequest request) {
    final deduped = <ChatTurn>[];
    final seen = <String>{};

    for (final item in request.context) {
      if (item.excludeFromContext) continue;
      final content = item.content.trim();
      if (content.isEmpty) continue;

      final key = '${item.role.name}:${content.toLowerCase()}';
      if (!seen.add(key)) continue;

      deduped.add(
        ChatTurn(
          role: item.role,
          content: content,
        ),
      );
    }

    final bounded = deduped.length > _maxContextTurns
        ? deduped.sublist(deduped.length - _maxContextTurns)
        : deduped;

    return request.copyWith(
      prompt: request.prompt.trim(),
      context: List<ChatTurn>.unmodifiable(bounded),
    );
  }

  List<AiMessage> _toAiMessages(List<ChatTurn> turns) {
    return turns
        .map(
          (turn) => AiMessage(
            role: switch (turn.role) {
              ChatRole.system => AiMessageRole.system,
              ChatRole.assistant => AiMessageRole.assistant,
              ChatRole.user => AiMessageRole.user,
            },
            content: turn.content,
          ),
        )
        .toList(growable: false);
  }

  CloudTaskClass _taskSignal(InferenceRequest request) {
    final currentText = request.prompt.trim().toLowerCase();
    final currentSignal = _classifyTaskText(currentText);
    if (currentSignal != CloudTaskClass.general) return currentSignal;

    // Prior user turns are consulted only for an explicit continuation. This
    // preserves "continua" / "go on" inside technical work without letting an
    // old coding topic classify unrelated later messages such as "grazie".
    if (!_containsAny(currentText, _continuationKeywords)) {
      return CloudTaskClass.general;
    }

    final recentUserContext = request.context.reversed
        .where((turn) => turn.role == ChatRole.user)
        .take(3)
        .map((turn) => turn.content)
        .join('\n')
        .toLowerCase();

    return _classifyTaskText(recentUserContext);
  }

  CloudTaskClass _classifyTaskText(String text) {
    if (_containsAny(text, _codingKeywords)) return CloudTaskClass.coding;
    if (_containsAny(text, _reasoningKeywords)) return CloudTaskClass.reasoning;
    return CloudTaskClass.general;
  }

  List<String> _providerOrder(
    CloudTaskClass signal, {
    String? pinnedProvider,
    required bool allowFailover,
    required bool enforceAutomaticPolicy,
    String? manualCloudProvider,
  }) {
    final available = _supportedProviders().toList(growable: false);
    final normalizedPinned = pinnedProvider?.trim();

    if (!allowFailover) {
      // An absent or removed destination is never permission to reroute.
      return normalizedPinned != null &&
              normalizedPinned.isNotEmpty &&
              available.contains(normalizedPinned)
          ? <String>[normalizedPinned]
          : const <String>[];
    }

    final preferred = _preferredProvider();
    final indexed = <_ProviderCandidate>[];

    for (var index = 0; index < available.length; index++) {
      final provider = available[index];
      final capability = switch (signal) {
        CloudTaskClass.coding => CloudProviderCapability.coding,
        CloudTaskClass.reasoning => CloudProviderCapability.reasoning,
        CloudTaskClass.general => CloudProviderCapability.general,
      };

      var score = 0.0;
      if (CloudProviderCatalog.supports(provider, capability)) score += 100;
      if (CloudProviderCatalog.supports(
        provider,
        CloudProviderCapability.general,
      )) {
        score += 10;
      }

      // Automatic routing keeps access semantics separate from billing cost:
      // durable recurring free tiers come first; explicitly opted-in
      // development/account-dependent free access forms a second fallback tier;
      // paid routes can follow only when the spending policy authorizes them.
      // Promotional credit and unknown access remain last and fail closed unless
      // the policy explicitly allows their use.
      if (enforceAutomaticPolicy) {
        switch (CloudProviderCatalog.accessClassFor(provider)) {
          case CloudProviderAccessClass.recurringFreeTier:
            score += 1000;
            break;
          case CloudProviderAccessClass.developmentPrototypeFreeAccess:
          case CloudProviderAccessClass.accountDependentFreeAccess:
            score += 500;
            break;
          case CloudProviderAccessClass.paid:
            break;
          case CloudProviderAccessClass.promoCredit:
          case CloudProviderAccessClass.unknown:
            score -= 500;
            break;
        }
      }

      if (preferred != null && preferred == provider) score += 25;
      if (normalizedPinned != null && normalizedPinned == provider) score += 1000;

      final health = _providerHealth[provider];
      if (health != null) {
        score += health.successRate * 20;
        if (health.averageLatencyMs != null) {
          score -= (health.averageLatencyMs! / 1000)
              .clamp(0.0, 15.0)
              .toDouble();
        }
        score -= health.consecutiveFailures * 12;
      } else {
        score += 20;
      }

      if (!_isProviderReady(
        provider,
        task: signal,
        enforceAutomaticPolicy:
            enforceAutomaticPolicy && provider != manualCloudProvider,
      )) {
        score -= 10000;
      }

      indexed.add(
        _ProviderCandidate(
          providerId: provider,
          score: score,
          originalIndex: index,
        ),
      );
    }

    indexed.sort((a, b) {
      // Explicitly selected Cloud providers retain first refusal. A fallback
      // may be attempted only under its own automatic eligibility policy.
      if (a.providerId != b.providerId) {
        if (a.providerId == manualCloudProvider) return -1;
        if (b.providerId == manualCloudProvider) return 1;
      }
      final score = b.score.compareTo(a.score);
      return score != 0 ? score : a.originalIndex.compareTo(b.originalIndex);
    });

    return indexed.map((candidate) => candidate.providerId).toList(growable: false);
  }

  bool _isDirectCloudRequest(InferenceRequest request) {
    return request.routeDirective == InferenceRouteDirective.cloudOnly;
  }

  String? _manualCloudProvider(InferenceRequest request) {
    final provider = request.cloudProviderId?.trim();
    return _isDirectCloudRequest(request) &&
            provider != null &&
            provider.isNotEmpty
        ? provider
        : null;
  }

  String _noReadyProviderMessage(
    List<String> providerOrder, {
    required CloudTaskClass task,
    required bool directCloud,
    required String? manualCloudProvider,
    required bool allowFailover,
  }) {
    if (!directCloud) {
      return fullyLocalNotice;
    }

    final candidates = providerOrder;

    if (candidates.isEmpty) {
      return allowFailover
          ? 'No Cloud AI provider is configured. '
              'Configure a provider in Settings > AI mode.'
          : 'Selected Cloud AI provider is unavailable or missing. '
              'Choose a provider in Settings > AI mode.';
    }

    final configured = candidates.where(_isProviderAvailable).toList();
    if (configured.isEmpty) {
      final preferred = _preferredProvider()?.trim();
      final provider = preferred != null &&
              preferred.isNotEmpty &&
              candidates.contains(preferred)
          ? preferred
          : candidates.first;
      return '${_providerDisplayName(provider)} not configured. '
          'Add an API key in Settings > AI mode.';
    }

    if (configured.every(
      (provider) => provider != manualCloudProvider &&
          !_automaticUseAllowedForTask(provider, task),
    )) {
      return automaticPolicyBlockedNotice;
    }

    final now = _now();
    for (final provider in configured) {
      final health = _providerHealth[provider];
      final manualCloud = provider == manualCloudProvider;
      if (!manualCloud && (health?.authBlockedUntil?.isAfter(now) ?? false)) {
        return '${_providerDisplayName(provider)} authentication failed. '
            'Verify your API key in Settings > AI mode.';
      }
      if (health?.rateLimitedUntil?.isAfter(now) ?? false) {
        return '${_providerDisplayName(provider)} rate limit reached. '
            'Retry later or choose another provider in Settings > AI mode.';
      }
      if (health?.quotaBlockedUntil?.isAfter(now) ?? false) {
        return '${_providerDisplayName(provider)} quota unavailable. '
            'Check the provider account or choose another provider in Settings > AI mode.';
      }
      if ((health?.unavailableUntil?.isAfter(now) ?? false) ||
          (!manualCloud && (health?.outputBlockedUntil?.isAfter(now) ?? false))) {
        return '${_providerDisplayName(provider)} temporarily unavailable. '
            'Check provider status or retry later in Settings > AI mode.';
      }
    }

    return 'Cloud AI providers are temporarily unavailable. '
        'Check provider status in Settings > AI mode.';
  }

  // Explicit NVIDIA prototype assignments belong to the requesting role,
  // not the global Assistant provider preference. Keep all other routes
  // unchanged and never forward an arbitrary model to another provider.
  String _requestModel(String provider, InferenceRequest request) {
    final model = request.modelId?.trim();
    if (provider == 'nvidiaNim' &&
        request.cloudProviderId == provider &&
        request.routeDirective == InferenceRouteDirective.cloudOnly &&
        !request.allowCloudProviderFailover &&
        model != null &&
        NvidiaNimLargeModels.isKnownPrototype(model)) {
      return model;
    }
    return _selectedModel(provider);
  }

  String _selectedModel(String provider) {
    final override = _modelForProvider(provider)?.trim();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return CloudProviderCatalog.defaultModelFor(provider);
  }

  bool _isProviderReady(
    String provider, {
    required CloudTaskClass task,
    required bool enforceAutomaticPolicy,
  }) {
    if (!_isProviderAvailable(provider)) return false;
    if (enforceAutomaticPolicy &&
        !_automaticUseAllowedForTask(provider, task)) {
      return false;
    }

    final state = _providerHealth.putIfAbsent(provider, _ProviderHealth.new);
    final now = _now();

    // A manually pinned provider may be retried after the user fixes the
    // API key. AUTO avoids repeatedly dispatching known bad credentials.
    if (enforceAutomaticPolicy &&
        ((state.authBlockedUntil?.isAfter(now) ?? false) ||
         (state.outputBlockedUntil?.isAfter(now) ?? false))) {
      return false;
    }
    if (state.rateLimitedUntil != null && state.rateLimitedUntil!.isAfter(now)) {
      return false;
    }
    if (state.quotaBlockedUntil != null && state.quotaBlockedUntil!.isAfter(now)) {
      return false;
    }
    if (state.unavailableUntil != null && state.unavailableUntil!.isAfter(now)) {
      return false;
    }

    return true;
  }

  bool _automaticUseAllowedForAnyTask(String provider) {
    if (_automaticUseAllowed(provider)) return true;
    return CloudTaskClass.values.any(
      (task) => _automaticUseAllowedForTask(provider, task),
    );
  }

  void _markSuccess(String provider, int latencyMs) {
    final state = _providerHealth.putIfAbsent(provider, _ProviderHealth.new);
    state.totalRequests++;
    state.successfulRequests++;
    state.consecutiveFailures = 0;
    state.lastError = null;
    state.authBlockedUntil = null;
    state.outputBlockedUntil = null;
    state.rateLimitedUntil = null;
    state.quotaBlockedUntil = null;
    state.unavailableUntil = null;
    state.recordLatency(latencyMs);
  }

  void _markFailure(
    String provider,
    Object failure,
    String message,
    int latencyMs,
  ) {
    final normalized = message.toLowerCase();
    final state = _providerHealth.putIfAbsent(provider, _ProviderHealth.new);
    state.totalRequests++;
    state.failedRequests++;
    state.consecutiveFailures++;
    state.lastError = message;
    state.recordLatency(latencyMs);

    final now = _now();
    if (failure is CloudFailure) {
      // HTTP metadata is structured at repository level. Preserve its
      // classification and Retry-After here instead of parsing the UI message
      // (a quota failure can also have HTTP status 429).
      final retryAfter = failure.retryAfter;
      final delay = retryAfter != null && retryAfter > Duration.zero
          ? retryAfter
          : null;
      switch (failure.kind) {
        case CloudFailureKind.authentication:
          state.authBlockedUntil = now.add(_authBackoff);
          return;
        case CloudFailureKind.incompleteOutput:
        case CloudFailureKind.emptyOutput:
        case CloudFailureKind.timeout:
          // An explicitly bound Workshop role has its own single compact retry.
          // Suppress repeated AUTO dispatch without blocking that existing path.
          state.outputBlockedUntil = now.add(delay ?? _temporaryFailureBackoff);
          return;
        case CloudFailureKind.network:
        case CloudFailureKind.providerUnavailable:
          state.unavailableUntil = now.add(delay ?? _temporaryFailureBackoff);
          return;
        case CloudFailureKind.rateLimit:
          state.rateLimitedUntil = now.add(delay ?? _rateLimitBackoff);
          return;
        case CloudFailureKind.quota:
          state.quotaBlockedUntil = now.add(delay ?? _quotaBackoff);
          return;
        case CloudFailureKind.unsupported:
        case CloudFailureKind.other:
          // An explicitly classified request/model rejection is not an
          // outage, rate limit or quota denial. Do not interpret its words.
          return;
      }
    }

    // Compatibility for older providers still returning unstructured errors.
    // A quota response may include HTTP 429: quota takes precedence.
    if (normalized.contains('quota') ||
        normalized.contains('credit') ||
        normalized.contains('insufficient')) {
      state.quotaBlockedUntil = now.add(_quotaBackoff);
      return;
    }
    if (normalized.contains('rate limit') || normalized.contains('429')) {
      state.rateLimitedUntil = now.add(_rateLimitBackoff);
      return;
    }
    if (normalized.contains('network') ||
        normalized.contains('connection') ||
        normalized.contains('unavailable')) {
      state.unavailableUntil = now.add(_temporaryFailureBackoff);
    }
  }

  CloudProviderStatusSnapshot _statusFor(String provider) {
    final health = _providerHealth.putIfAbsent(provider, _ProviderHealth.new);
    final now = _now();
    final configured = _isProviderAvailable(provider);

    if (!configured) {
      return CloudProviderStatusSnapshot(
        providerId: provider,
        state: CloudProviderOperationalState.authRequired,
        modelId: _selectedModel(provider),
        totalRequests: health.totalRequests,
        failedRequests: health.failedRequests,
        lastError: health.lastError,
        averageLatencyMs: health.averageLatencyMs,
      );
    }

    if (!_automaticUseAllowedForAnyTask(provider)) {
      return _snapshot(
        provider,
        health,
        CloudProviderOperationalState.policyBlocked,
      );
    }

    if (health.authBlockedUntil?.isAfter(now) ?? false) {
      return _snapshot(provider, health, CloudProviderOperationalState.authRequired,
        retryAt: health.authBlockedUntil);
    }
    if (health.rateLimitedUntil?.isAfter(now) ?? false) {
      return _snapshot(
        provider,
        health,
        CloudProviderOperationalState.rateLimited,
        retryAt: health.rateLimitedUntil,
      );
    }
    if (health.quotaBlockedUntil?.isAfter(now) ?? false) {
      return _snapshot(
        provider,
        health,
        CloudProviderOperationalState.quotaExhausted,
        retryAt: health.quotaBlockedUntil,
      );
    }
    if (health.unavailableUntil?.isAfter(now) ?? false) {
      return _snapshot(
        provider,
        health,
        CloudProviderOperationalState.temporarilyUnavailable,
        retryAt: health.unavailableUntil,
      );
    }
    if (health.outputBlockedUntil?.isAfter(now) ?? false) {
      return _snapshot(provider, health,
        CloudProviderOperationalState.temporarilyUnavailable,
        retryAt: health.outputBlockedUntil);
    }
    if (health.lastError != null && health.consecutiveFailures > 0) {
      return _snapshot(
        provider,
        health,
        CloudProviderOperationalState.error,
      );
    }

    return _snapshot(provider, health, CloudProviderOperationalState.ready);
  }

  CloudProviderStatusSnapshot _snapshot(
    String provider,
    _ProviderHealth health,
    CloudProviderOperationalState state, {
    DateTime? retryAt,
  }) {
    return CloudProviderStatusSnapshot(
      providerId: provider,
      state: state,
      modelId: _selectedModel(provider),
      totalRequests: health.totalRequests,
      failedRequests: health.failedRequests,
      lastError: health.lastError,
      retryAt: retryAt,
      averageLatencyMs: health.averageLatencyMs,
    );
  }

  String _cacheKey(
    List<String> providerOrder,
    InferenceRequest request,
    CloudTaskClass signal,
  ) {
    final contextHash = Object.hashAll(
      request.context.map(
        (turn) => Object.hash(turn.role.name, turn.content),
      ),
    );
    final modelsHash = Object.hashAll(
      providerOrder.map((provider) => _requestModel(provider, request)),
    );
    final contentHash = Object.hash(
      request.systemPrompt ?? '',
      request.prompt,
      contextHash,
      modelsHash,
      signal.name,
      request.maxTokens,
      request.temperature,
      request.cloudProviderId ?? '',
      request.allowCloudProviderFailover,
    );
    return '${providerOrder.join(">")}::$contentHash';
  }

  void _putCache(String key, _CachedCloudResponse value) {
    _responseCache[key] = value;
    while (_responseCache.length > _maxCacheEntries) {
      _responseCache.remove(_responseCache.keys.first);
    }
  }

  String _mapError(Object error, String provider) {
    // Keep quota and rate-limit semantics even when both use HTTP 429.
    // Only format known fields: never show raw provider payloads or secrets.
    if (error is CloudFailure) {
      // Only this final, closed failure type can preserve direct Copilot
      // guidance without allowing arbitrary upstream text into the UI.
      if (error is CopilotDirectBadRequestFailure && provider == 'copilot') {
        return error.message;
      }
      final httpStatus = error.statusCode == null
          ? ''
          : ' (HTTP ${error.statusCode})';
      switch (error.kind) {
        case CloudFailureKind.authentication:
          return '${_providerDisplayName(provider)} authentication failed$httpStatus.';
        case CloudFailureKind.incompleteOutput:
          // Preserve the existing Workshop retry contract for known length
          // finish reasons only; never return arbitrary provider error text.
          final reason = RegExp(
            r'\((length|max_tokens|max_output_tokens|max_tokens_reached)\)\.$',
            caseSensitive: false,
          ).firstMatch(error.message)?.group(1)?.toLowerCase();
          return '${_providerDisplayName(provider)} response was incomplete'
              '${reason == null ? "." : " ($reason)."}';
        case CloudFailureKind.emptyOutput:
          return '${_providerDisplayName(provider)} returned an empty response.';
        case CloudFailureKind.timeout:
          return '${_providerDisplayName(provider)} timed out.';
        case CloudFailureKind.quota:
          return '${_providerDisplayName(provider)} quota unavailable$httpStatus.';
        case CloudFailureKind.rateLimit:
          return '${_providerDisplayName(provider)} rate limit reached$httpStatus.';
        case CloudFailureKind.network:
          return '${_providerDisplayName(provider)} network unavailable$httpStatus.';
        case CloudFailureKind.providerUnavailable:
          return '${_providerDisplayName(provider)} provider temporarily overloaded$httpStatus.';
        case CloudFailureKind.unsupported:
        case CloudFailureKind.other:
          if (error.statusCode == 400) {
            return '${_providerDisplayName(provider)} rejected the request$httpStatus.';
          }
          // Preserve existing typed application guidance without using it
          // to infer a different failure class. A non-400 provider HTTP
          // error is rendered only with its known status.
          if (error.statusCode != null) {
            return '${_providerDisplayName(provider)} API error$httpStatus.';
          }
          return error.message;
      }
    }
    final rawMessage = error is Failure ? error.message : error.toString();
    final normalized = rawMessage.toLowerCase();
    if (normalized.trim().isEmpty) {
      return '${_providerDisplayName(provider)} is unavailable right now.';
    }
    if (normalized.contains('cancelled')) {
      return 'Inference cancelled.';
    }
    if (normalized.contains('401') ||
        normalized.contains('403') ||
        normalized.contains('unauthorized') ||
        normalized.contains('invalid api key') ||
        normalized.contains('authentication')) {
      return '${_providerDisplayName(provider)} authentication failed.';
    }
    if (normalized.contains('quota') ||
        normalized.contains('credit') ||
        normalized.contains('insufficient')) {
      return '${_providerDisplayName(provider)} quota unavailable.';
    }
    if (normalized.contains('429') || normalized.contains('rate limit')) {
      return '${_providerDisplayName(provider)} rate limit reached.';
    }
    if (normalized.contains('socketexception') ||
        normalized.contains('network') ||
        normalized.contains('connection')) {
      return '${_providerDisplayName(provider)} network unavailable.';
    }
    if (normalized.contains('not configured')) {
      return '${_providerDisplayName(provider)} not configured.';
    }
    return rawMessage;
  }

  bool _containsAny(String text, Set<String> values) {
    for (final value in values) {
      if (text.contains(value)) return true;
    }
    return false;
  }

  static const Set<String> _continuationKeywords = <String>{
    'continua',
    'continuare',
    'continue',
    'go on',
    'proceed',
    'prosegui',
    'proseguiamo',
    'vai avanti',
    'avanti',
    'riprendi',
    'stesso lavoro',
    'come prima',
  };

  static const Set<String> _codingKeywords = <String>{
    'code',
    'coding',
    'codice',
    'bug',
    'debug',
    'refactor',
    'algorithm',
    'function',
    'funzione',
    'class',
    'classe',
    'typescript',
    'flutter',
    'dart',
    'python',
    'java',
    'rust',
    'stack trace',
    'stacktrace',
    'repository',
    'github',
    'build',
    'compilazione',
    'compilare',
  };

  static const Set<String> _reasoningKeywords = <String>{
    'reason',
    'reasoning',
    'analyze',
    'analysis',
    'analizza',
    'analisi',
    'compare',
    'confronta',
    'confronto',
    'tradeoff',
    'proof',
    'explain why',
    'decision',
    'decisione',
    'strategy',
    'strategia',
    'plan',
    'pianifica',
    'pianificazione',
    'architettura',
  };
}

class _ProviderCandidate {
  const _ProviderCandidate({
    required this.providerId,
    required this.score,
    required this.originalIndex,
  });

  final String providerId;
  final double score;
  final int originalIndex;
}

class _CachedCloudResponse {
  const _CachedCloudResponse({
    required this.response,
    required this.providerId,
  });

  final AiResponse response;
  final String providerId;
}

class _ProviderHealth {
  int totalRequests = 0;
  int successfulRequests = 0;
  int failedRequests = 0;
  int consecutiveFailures = 0;
  String? lastError;
  DateTime? authBlockedUntil;
  DateTime? outputBlockedUntil;
  DateTime? rateLimitedUntil;
  DateTime? quotaBlockedUntil;
  DateTime? unavailableUntil;
  double? averageLatencyMs;

  double get successRate {
    if (totalRequests <= 0) return 1.0;
    return (successfulRequests / totalRequests)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  void recordLatency(int latencyMs) {
    if (latencyMs < 0) return;
    averageLatencyMs = averageLatencyMs == null
        ? latencyMs.toDouble()
        : (averageLatencyMs! * 0.7) + (latencyMs * 0.3);
  }
}
