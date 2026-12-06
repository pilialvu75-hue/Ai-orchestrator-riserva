import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('W4 server broker keeps provider selection and secrets server-side', () {
    final inference =
        File('functions/api/cantiere/inference.js').readAsStringSync();
    final capabilities =
        File('functions/api/cantiere/capabilities.js').readAsStringSync();

    for (final source in <String>[inference, capabilities]) {
      expect(source, contains('CANTIERE_CLOUD_ROUTES_JSON'));
      expect(source, contains("url.protocol !== 'https:'"));
      expect(source, contains('env[apiKeySecret]'));
    }

    expect(inference, contains("'architecture_reasoning'"));
    expect(inference, contains("'coding'"));
    expect(inference, contains("'review'"));
    expect(inference, contains("'orchestration'"));
    expect(inference, contains('MAX_MESSAGES = 32'));
    expect(inference, contains('MAX_TOTAL_CHARS = 60000'));
    expect(inference, contains('max_tokens: params.maxTokens'));
    expect(inference, contains('Authorization:'));
    expect(inference, contains(r'Bearer ${apiKey}'));

    // NVIDIA/OpenAI-compatible chat endpoints accept at most one optional
    // leading system message and then alternating user/assistant turns. Browser
    // history can add another system fragment, so the broker normalizes those
    // fragments into one leading system message before calling the provider.
    expect(inference, contains('const systemParts = []'));
    expect(inference, contains("if (row.role === 'system')"));
    expect(inference, contains("systemParts.join('\\n\\n')"));
    expect(inference, contains("messages.push({ role: 'system'"));
    expect(
      inference,
      contains('conversation[index - 1].role === conversation[index].role'),
    );

    // Free/hosted providers can transiently throttle or return 5xx. The broker
    // retries once server-side without exposing secrets or provider details to
    // the browser, then continues through the configured route fallbacks.
    expect(inference, contains('MAX_ROUTE_ATTEMPTS = 2'));
    expect(inference, contains('status === 429'));
    expect(inference, contains('status >= 500 && status <= 504'));
    expect(inference, contains("response.headers.get('retry-after')"));

    // NVIDIA hosted endpoints may return HTTP 202 while the invocation is
    // still pending. The broker must keep that request identity server-side
    // and poll the provider status endpoint instead of misclassifying the
    // pending response as an empty/malformed HTTP 502.
    expect(inference, contains('MAX_PENDING_POLLS = 20'));
    expect(inference, contains("response.status !== 202"));
    expect(inference, contains("response.headers.get('nvcf-reqid')"));
    expect(inference, contains('/v1/status/'));
    expect(inference, contains('resolvePendingResponse'));

    // A provider HTTP status must be reported only if an upstream HTTP
    // response was actually received. Transport errors and broker timeouts
    // retain failureKind without inventing an NVIDIA status.
    expect(
      inference,
      contains(
        'function upstreamError(status, failureKind, routeId, confirmedUpstreamStatus)',
      ),
    );
    expect(inference, contains('confirmedUpstreamStatus >= 400'));
    expect(inference, contains('confirmedUpstreamStatus <= 599'));
    expect(
      inference,
      contains('upstreamStatus !== null ? { upstreamStatus } : {}'),
    );
    expect(inference, contains('lastConfirmedUpstreamStatus = result.upstreamStatus'));
    expect(inference, contains('lastConfirmedUpstreamStatus,'));
    expect(inference, contains("failureKind: 'upstream_http_rejection'"));

    // The server pins OpenRouter to the free Gemma variant.
    expect(inference, isNot(contains('api.openai.com')));
    expect(inference, contains('google/gemma-4-31b-it:free'));
    // The new builder has a *server-side* exact NVIDIA trial allowlist.
    // The endpoint must never be supplied by the browser as a selectable
    // upstream URL; explicit route ids are validated on this server.
    expect(inference, contains('NVIDIA_TRIAL_ENDPOINT'));
    expect(inference, contains('route.endpoint !== NVIDIA_TRIAL_ENDPOINT'));
    final browser = File(
      'lib/app_factory/workshop/web/workshop_web_generator_page.dart',
    ).readAsStringSync();
    expect(browser, isNot(contains('integrate.api.nvidia.com')));
    expect(browser, isNot(contains('openrouter.ai')));
    expect(browser, isNot(contains('generativelanguage.googleapis.com')));
    expect(browser, isNot(contains('apiKeySecret')));
    expect(inference, isNot(contains('sk-')));
  });

  test('W4 broker exposes only bounded capability health', () {
    final capabilities =
        File('functions/api/cantiere/capabilities.js').readAsStringSync();

    expect(capabilities, contains("mode: 'auto'"));
    expect(capabilities, contains('Object.keys(routes)'));
    expect(capabilities, contains('freeProviderModels(context.env)'));
    expect(capabilities, isNot(contains('apiKey:')));
    expect(capabilities, isNot(contains('endpoint:')));
  });

  test('Web dictation requests microphone permission and exposes failures', () {
    final audio = File(
      'lib/app_factory/workshop/web/workshop_web_browser_audio_web.dart',
    ).readAsStringSync();

    expect(audio, contains('mediaDevices.getUserMedia'));
    expect(audio, contains('track.stop()'));
    expect(audio, contains("'not-allowed' || 'service-not-allowed'"));
    expect(audio, contains("'network'"));
    expect(audio, contains("'no-speech'"));
    expect(audio, contains('Controlli sito'));
  });
}
