import 'dart:convert';
import 'package:ai_orchestrator/core/runtime/inference/local_model_identity_receipt.dart';

import 'package:ai_orchestrator/core/diagnostics/public_log_projection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const time = '[2026-09-06T02:57:18.238076]';

  group('Boot phase public diagnostics', () {
    test('exports closed boot receipts and accepts repeated logger tag', () {
      for (final phase in <String>[
        'log_persistence', 'bootstrap_total', 'services_total', 'package_info',
        'custom_providers', 'cloud_credentials', 'dependencies', 'updater_setup',
        'routing', 'warmup_total', 'database', 'runtime_mode', 'model_checks',
        'local_runtime_diagnostics', 'legal_gate',
      ]) {
        final row = jsonDecode(publicLogProjection(
          '$time [BOOT_PHASE] [BOOT_PHASE] phase=$phase elapsed_ms=1234 outcome=ok',
        )!) as Map<String, dynamic>;
        expect(row, {
          'time': '2026-09-06T02:57:18.238076',
          'event': 'BOOT_PHASE', 'phase': phase, 'elapsed_ms': 1234,
          'outcome': 'ok',
        });
      }
      expect(jsonDecode(publicLogProjection(
        '$time [BOOT_PHASE] phase=database elapsed_ms=0 outcome=error',
      )!)['outcome'], 'error');
    });
    test('rejects unknown phases, invalid metrics and extra fields', () {
      for (final payload in <String>[
        'phase=secret elapsed_ms=1 outcome=ok',
        'phase=database elapsed_ms=-1 outcome=ok',
        'phase=database elapsed_ms=9999999999 outcome=ok',
        'phase=database elapsed_ms=1 outcome=private',
        'phase=database elapsed_ms=1 outcome=ok path=/private/file',
        'phase=database elapsed_ms=1 outcome=ok\nprivate text',
      ]) {
        expect(publicLogProjection('$time [BOOT_PHASE] $payload'), isNull);
      }
    });
  });

  group('Context receipts #839', () {
    const rebuild = 'history_turns=30 selected_turns=24 trimmed_recent_turns=10 '
        'recall_candidate_turns=4 recall_selected_turns=4 '
        'recall_intent=true recall_requested=true';
    const composed = 'turns=2 chars=13 original_turns=4 original_chars=34';
    const budget = 'composition=standard_template prompt_tokens=270 '
        'max_prompt_tokens=1408 original_turns=6 selected_turns=4 trimmed_turns=2 '
        'generation_reserve=96 safety_margin=32 fits=true';
    const warm = 'composition=stock_warm_prefix prompt_tokens=200 '
        'max_prompt_tokens=1016 original_turns=2 selected_turns=2 trimmed_turns=0 '
        'generation_reserve=512 safety_margin=8 fits=true';

    test('exports exact bounded context counts, never identifiers or content', () {
      expect(jsonDecode(publicLogProjection('$time [CONTEXT_REBUILD] $rebuild')!), {
        'time': '2026-09-06T02:57:18.238076', 'event': 'CONTEXT_REBUILD',
        'history_turns': 30, 'selected_turns': 24, 'trimmed_recent_turns': 10,
        'recall_candidate_turns': 4, 'recall_selected_turns': 4,
        'recall_intent': true, 'recall_requested': true,
      });
      expect(jsonDecode(publicLogProjection('$time [PROMPT_CONTEXT_SIZE] $composed')!), {
        'time': '2026-09-06T02:57:18.238076', 'event': 'PROMPT_CONTEXT_SIZE',
        'bounded_turns': 2, 'bounded_chars': 13,
        'cleaned_turns': 4, 'cleaned_chars': 34,
      });
      expect(jsonDecode(publicLogProjection('$time [CONTEXT_TOKEN_BUDGET] $budget')!), {
        'time': '2026-09-06T02:57:18.238076', 'event': 'CONTEXT_TOKEN_BUDGET',
        'composition': 'standard_template', 'prompt_tokens': 270,
        'max_prompt_tokens': 1408, 'original_turns': 6,
        'selected_turns': 4, 'trimmed_turns': 2, 'generation_reserve': 96,
        'safety_margin': 32, 'fits': true,
      });
      expect(jsonDecode(publicLogProjection('$time [CONTEXT_TOKEN_BUDGET] $warm')!)['composition'],
          'stock_warm_prefix');
      final unknown = budget.replaceFirst('prompt_tokens=270', 'prompt_tokens=-1')
          .replaceFirst('fits=true', 'fits=false');
      expect(jsonDecode(publicLogProjection('$time [CONTEXT_TOKEN_BUDGET] $unknown')!)['fits'], false);
    });

    test('rejects inconsistent values, identity, malformed grammar and extra tails', () {
      for (final invalid in [
        '$rebuild session=secret', 'session=secret $rebuild', '$rebuild\\nprivate',
        rebuild.replaceFirst('selected_turns=24', 'selected_turns=25'),
        rebuild.replaceFirst('trimmed_recent_turns=10', 'trimmed_recent_turns=-1'),
        rebuild.replaceFirst('history_turns=30', 'history_turns=9999999999'),
        rebuild.replaceFirst('recall_candidate_turns=4', 'recall_candidate_turns=2'),
        rebuild.replaceFirst('recall_intent=true', 'recall_intent=false'),
        rebuild.replaceFirst('recall_requested=true', 'recall_requested=false'),
      ]) {
        expect(publicLogProjection('$time [CONTEXT_REBUILD] $invalid'), isNull, reason: invalid);
      }
      for (final invalid in [
        '$composed text=private', '$composed hash=abc', '$composed\\n',
        composed.replaceFirst('turns=2', 'turns=5'),
        composed.replaceFirst('chars=13', 'chars=99'),
        composed.replaceFirst('original_turns=4', 'original_turns=-1'),
      ]) {
        expect(publicLogProjection('$time [PROMPT_CONTEXT_SIZE] $invalid'), isNull, reason: invalid);
      }
      for (final invalid in [
        '$budget session=private', '$budget path=/private/file', '$budget\\nprivate',
        budget.replaceFirst('composition=standard_template', 'composition=private'),
        budget.replaceFirst('selected_turns=4', 'selected_turns=3'),
        budget.replaceFirst('prompt_tokens=270', 'prompt_tokens=-1'),
        budget.replaceFirst('prompt_tokens=270', 'prompt_tokens=1409'),
        budget.replaceFirst('fits=true', 'fits=false'),
        budget.replaceFirst('generation_reserve=96', 'generation_reserve=0'),
        warm.replaceFirst('trimmed_turns=0', 'trimmed_turns=1'),
        warm.replaceFirst('selected_turns=2', 'selected_turns=1')
            .replaceFirst('trimmed_turns=0', 'trimmed_turns=1'),
      ]) {
        expect(publicLogProjection('$time [CONTEXT_TOKEN_BUDGET] $invalid'), isNull, reason: invalid);
      }
      expect(publicLogProjection('$time [TOKEN_CONTEXT_BUDGET] session=private $budget'), isNull);
    });
  });

  group('Android prompt budget public diagnostics', () {
    test('exports the closed generation stage without error text', () {
      final result = jsonDecode(publicLogProjection(
        '$time [GENERATION_ERROR] stage=prompt_budget '
        'message=Private user text details=/data/user/private',
      )!) as Map<String, dynamic>;
      expect(result, {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'GENERATION_ERROR',
        'stage': 'prompt_budget',
      });
      final unknown = jsonDecode(publicLogProjection(
        '$time [GENERATION_ERROR] stage=private_token message=secret',
      )!) as Map<String, dynamic>;
      expect(unknown, {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'GENERATION_ERROR',
      });
    });

    test('exports only the typed base prompt failure counters', () {
      final result = jsonDecode(publicLogProjection(
        '$time [RUNTIME_FAILURE_DIAGNOSTIC] stage=prompt_budget '
        'reason=base_prompt_exceeds_context runtime=android_ffi '
        'context_capacity=1536 prompt_tokens=3538 requested_max_tokens=1024 '
        'generation_reserve=0 safety_margin=32 trimmed_turns=0',
      )!) as Map<String, dynamic>;
      expect(result, {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'RUNTIME_FAILURE_DIAGNOSTIC',
        'stage': 'prompt_budget',
        'reason': 'base_prompt_exceeds_context',
        'runtime': 'android_ffi',
        'context_capacity': 1536,
        'prompt_tokens': 3538,
        'requested_max_tokens': 1024,
        'generation_reserve': 0,
        'safety_margin': 32,
        'trimmed_turns': 0,
      });
    });

    test('exports the trim limit and rejects sensitive extra fields', () {
      const payload = 'stage=prompt_budget reason=context_trim_exhausted '
          'runtime=android_ffi context_capacity=1536 prompt_tokens=-1 '
          'max_prompt_tokens=736 requested_max_tokens=1024 '
          'generation_reserve=768 safety_margin=32 trimmed_turns=4';
      final result = jsonDecode(publicLogProjection(
        '$time [RUNTIME_FAILURE_DIAGNOSTIC] $payload',
      )!) as Map<String, dynamic>;
      expect(result['max_prompt_tokens'], 736);
      expect(result['prompt_tokens'], -1);
      expect(result['trimmed_turns'], 4);
      for (final invalid in [
        '$payload prompt=private',
        '$payload session=private',
        payload.replaceFirst('android_ffi', 'private'),
        payload.replaceFirst('max_prompt_tokens=736 ', ''),
        payload.replaceFirst('prompt_tokens=-1', 'prompt_tokens=-2'),
        payload.replaceFirst('context_capacity=1536', 'context_capacity=9999999999'),
        payload.replaceFirst('context_trim_exhausted', 'base_prompt_exceeds_context'),
      ]) {
        expect(publicLogProjection(
          '$time [RUNTIME_FAILURE_DIAGNOSTIC] $invalid',
        ), isNull, reason: invalid);
      }
    });
  });

  group('LOCAL model execution public evidence', () {
    test('exports only completed model names and a true switch', () {
      final first = jsonDecode(publicLogProjection(
        '$time [LOCAL_MODEL_USED] model=qwen2_5_3b_instruct '
        'previous=none changed=false',
      )!) as Map<String, dynamic>;
      expect(first, {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'LOCAL_MODEL_USED',
        'model': 'qwen2_5_3b_instruct',
        'previous': 'none',
        'changed': false,
      });
      final switched = jsonDecode(publicLogProjection(
        '$time [LOCAL_MODEL_USED] model=phi3_5_mini '
        'previous=qwen2_5_3b_instruct changed=true',
      )!) as Map<String, dynamic>;
      expect(switched['changed'], true);
      expect(switched['model'], 'phi3_5_mini');
      expect(switched['previous'], 'qwen2_5_3b_instruct');
    });

    test('native file private receipt rejects injected paths or extra fields', () {
      final result = LocalModelIdentityReceipt.nativeFile(
        runtimeAlias:'qwen3_1_7b',
        fileName:'chimera-qwen3-0.6b.gguf',
        observedBytes:397000000,
      );
      expect(result,
        '[LOCAL_NATIVE_FILE_RECEIPT] runtime_alias=qwen3_1_7b filename=chimera-qwen3-0.6b.gguf observed_bytes=397000000 evidence=resolved_file_session_active');
      expect(publicLogProjection('$time $result'),isNull);
      final unsafe = LocalModelIdentityReceipt.nativeFile(
        runtimeAlias:'qwen3 path=private',
        fileName:'/private/path.gguf',
        observedBytes:8,
      );
      expect(unsafe,contains('runtime_alias=unknown filename=unknown'));
      expect(unsafe,isNot(contains('private')));
    });

    test('never exports local imported selection/native file identity receipts', () {
      expect(publicLogProjection(
        '$time [LOCAL_MODEL_SELECTION_RECEIPT] catalog_id=local_import_synthetic_06 runtime_alias=qwen3_1_7b previous_catalog_id=none changed=false filename=chimera-qwen3-0.6b.gguf bytes=397000000 size_label=0.6B evidence=selected_request_terminal',
      ),isNull);
      expect(publicLogProjection(
        '$time [LOCAL_NATIVE_FILE_RECEIPT] runtime_alias=qwen3_1_7b filename=chimera-qwen3-0.6b.gguf observed_bytes=397000000 evidence=resolved_file_session_active',
      ),isNull);
    });

    test('rejects conflicting, malformed and privacy-unsafe signals', () {
      const invalid = [
        'model=qwen2_5_3b_instruct previous=none changed=true',
        'model=qwen2_5_3b_instruct previous=qwen2_5_3b_instruct changed=true',
        'model=qwen2_5_3b_instruct previous=phi3_5_mini changed=false',
        'model=qwen2_5_3b_instruct previous=none changed=false prompt=private',
        'model=qwen2_5_3b_instruct previous=none changed=false\\npath=private',
        'model=private/name previous=none changed=false',
        'model=qwen2_5_3b_instruct previous=none changed=maybe',
      ];
      for (final value in invalid) {
        expect(publicLogProjection('$time [LOCAL_MODEL_USED] $value'),
            isNull, reason: value);
      }
    });
  });


  group('Cantiere Engineer output public projection', () {
    test('exports only numeric counters and closed terminal/status enums', () {
      final row = jsonDecode(publicLogProjection(
        '$time [WORKSHOP_ENGINEER_OUTPUT] '
        'outcome=success terminal=success budget=640 '
        'tokens=640 chars=1402 has_text=1',
      )!) as Map<String, dynamic>;
      expect(row, <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'WORKSHOP_ENGINEER_OUTPUT',
        'outcome': 'success',
        'terminal': 'success',
        'budget': 640,
        'tokens': 640,
        'chars': 1402,
        'has_text': true,
      });
      expect(row.containsKey('prompt'), isFalse);
      expect(row.containsKey('projectId'), isFalse);
      expect(row.containsKey('session'), isFalse);
      expect(row.containsKey('source'), isFalse);
    });

    test('preserves explicit unknown budget and non-success result', () {
      final row = jsonDecode(publicLogProjection(
        '$time [WORKSHOP_ENGINEER_OUTPUT] '
        'outcome=incomplete terminal=modelUnavailable budget=-1 '
        'tokens=0 chars=0 has_text=0',
      )!) as Map<String, dynamic>;
      expect(row['budget'], -1);
      expect(row['tokens'], 0);
      expect(row['has_text'], false);
      expect(row['outcome'], 'incomplete');
      expect(row['terminal'], 'modelUnavailable');
    });

    test('fails closed on sensitive, malformed or out-of-bounds fields', () {
      const invalid = <String>[
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1 prompt=private-secret',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1 /data/user/private',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1 session=private-secret',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1\nsource=private-secret',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1 model=Qwen',
        'outcome=success terminal=success budget=640 tokens=-1 '
            'chars=200 has_text=1',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=-1 has_text=1',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=true',
        'outcome=secret terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1',
        'outcome=success terminal=private budget=640 tokens=120 '
            'chars=200 has_text=1',
        'outcome=success terminal=success budget=9999999999 tokens=120 '
            'chars=200 has_text=1',
        'outcome=success terminal=success budget=640 tokens=1000000000 '
            'chars=200 has_text=1',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1 ',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200 has_text=1\n',
        'outcome=success terminal=success budget=640 tokens=120 '
            'chars=200',
      ];
      for (final raw in invalid) {
        expect(
          publicLogProjection('$time [WORKSHOP_ENGINEER_OUTPUT] $raw'),
          isNull,
          reason: raw,
        );
      }
      expect(publicLogProjection(
        '[no-time] [WORKSHOP_ENGINEER_OUTPUT] '
        'outcome=success terminal=success budget=640 '
        'tokens=100 chars=200 has_text=1',
      ), isNull);
    });
  });

  test('exports platform diagnostics session without device identity', () {
    final line = publicLogProjection(
      '$time [DIAGNOSTICS_SESSION] '
      'platform=windows transport=github_releases enabled=true',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'DIAGNOSTICS_SESSION',
        'platform': 'windows',
        'transport': 'github_releases',
        'enabled': true,
      },
    );
  });

  test('exports classified unsendable runtime object without exception text',
      () {
    final line = publicLogProjection(
      '$time [LOCAL_RUNTIME_ERROR] '
      'stage=validation reason=unsendable_isolate_object '
      'object=custom_zone',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'LOCAL_RUNTIME_ERROR',
        'stage': 'validation',
        'reason': 'unsendable_isolate_object',
        'object': 'custom_zone',
      },
    );
  });

  test('rejects extended runtime diagnostics payloads', () {
    expect(
      publicLogProjection(
        '$time [LOCAL_RUNTIME_ERROR] '
        'stage=validation reason=unsendable_isolate_object '
        'object=timer message=private-path',
      ),
      isNull,
    );
  });

  test('never exports arbitrary crash text or credentials', () {
    final line = publicLogProjection(
      '$time [TTS_FAIL] secret=ghp_private /data/user/private '
      'user@example.com',
    );
    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'TTS_FAIL',
      },
    );
  });

  test('ignores tags injected in free text and unknown events', () {
    expect(
      publicLogProjection('$time [LOG] prompt=hello [TTS_FAIL]'),
      isNull,
    );
    expect(publicLogProjection('user text [TTS_FAIL]'), isNull);
  });

  test('exports numeric Android exit details but not abort payload', () {
    final line = publicLogProjection(
      '$time [ANDROID_PROCESS_EXIT_HISTORY] '
      '{"reason_code":5,"status":6,"abort_message":"private prompt",'
      '"process":"private"}',
    );
    expect(jsonDecode(line!)['reason_code'], 5);
    expect(line, isNot(contains('private')));
  });

  test('exports closed managed crash categories without exception text', () {
    for (final cause in [
      'foreground_start_timeout',
      'foreground_start_disallowed',
      'foreground_bad_notification',
      'security_exception',
      'managed_other',
      'private exception message'
    ]) {
      final line = publicLogProjection('$time [ANDROID_PROCESS_EXIT_HISTORY] '
          '${jsonEncode({
            'reason_code': 4,
            'managed_cause': cause,
            'description': 'private exception message'
          })}');
      expect(jsonDecode(line!)['managed_cause'],
          cause.startsWith('private') ? isNull : cause);
      expect(line, isNot(contains('private')));
    }
  });

  test('exports only canonical Cloud provider attempts', () {
    final line = publicLogProjection(
      '$time [TOKEN_STREAM] [TOKEN_STREAM] notice session=default '
      'notice="cloud_provider:claude"',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'CLOUD_PROVIDER_ATTEMPT',
        'provider': 'claude',
      },
    );
    expect(line, isNot(contains('session')));
  });

  test('exports current built-in Cloud provider attempts', () {
    final line = publicLogProjection(
      '$time [TOKEN_STREAM] [TOKEN_STREAM] notice session=default '
      'notice="cloud_provider:nvidiaNim"',
    );

    expect(jsonDecode(line!)['provider'], 'nvidiaNim');
  });

  test('never exports token stream text or unknown provider names', () {
    expect(
      publicLogProjection(
        '$time [TOKEN_STREAM] [TOKEN_STREAM] token=private-conversation',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [TOKEN_STREAM] [TOKEN_STREAM] notice session=default '
        'notice="cloud_provider:private-provider"',
      ),
      isNull,
    );
  });

  test('exports closed Cloud routing fields without conversation data', () {
    final line = publicLogProjection(
      '$time [CLOUD_ROUTING] task=coding cost=paid provider=openAi '
      'decision=attempt reason=dispatch',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'CLOUD_ROUTING',
        'task': 'coding',
        'cost': 'paid',
        'provider': 'openAi',
        'decision': 'attempt',
        'reason': 'dispatch',
      },
    );
  });

  test('exports direct Copilot 400 categories and rejects extra fields', () {
    for (final reason in [
      'unknown',
      'modelNotAvailable',
      'temperatureRejected',
      'maxTokensRejected',
    ]) {
      final line = publicLogProjection(
        '$time [COPILOT_DIRECT_HTTP_400] reason=$reason',
      );
      expect(jsonDecode(line!), <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'COPILOT_DIRECT_HTTP_400',
        'reason': reason,
      });
    }
    expect(publicLogProjection(
      '$time [COPILOT_DIRECT_HTTP_400] reason=private-token',
    ), isNull);
    expect(publicLogProjection(
      '$time [COPILOT_DIRECT_HTTP_400] reason=unknown token=private',
    ), isNull);
  });

  test('exports only closed HTTP 429 receipt fields', () {
    final line = publicLogProjection(
      '$time [CLOUD_HTTP_FAILURE] provider=mistral status=429 '
      'model_class=small retry_after_s=7 limit_hint=rps',
    );
    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'CLOUD_HTTP_FAILURE',
        'provider': 'mistral',
        'http_status': 429,
        'model_class': 'small',
        'retry_after_s': 7,
        'limit_hint': 'rps',
      },
    );
  });

  test('HTTP error projection fails closed on injected or invalid fields', () {
    const safe = '[CLOUD_HTTP_FAILURE] provider=mistral status=429 '
        'model_class=large4 retry_after_s=none limit_hint=quota';
    expect(publicLogProjection('$time $safe response=private'), isNull);
    expect(
      publicLogProjection(
        '$time [CLOUD_HTTP_FAILURE] provider=mistral status=429 '
        'model_class=private-model retry_after_s=none limit_hint=quota',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [CLOUD_HTTP_FAILURE] provider=mistral status=200 '
        'model_class=small retry_after_s=none limit_hint=unknown',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [CLOUD_HTTP_FAILURE] provider=mistral status=429 '
        'model_class=small retry_after_s=99999 limit_hint=unknown',
      ),
      isNull,
    );
  });

  test('exports only the generic label for custom Cloud providers', () {
    final line = publicLogProjection(
      '$time [CLOUD_ROUTING] task=reasoning cost=freeTier provider=custom '
      'decision=success reason=completed',
    );

    expect(jsonDecode(line!)['provider'], 'custom');
    expect(line, isNot(contains('private-provider')));
  });

  test('rejects malformed or extended Cloud routing events', () {
    expect(
      publicLogProjection(
        '$time [CLOUD_ROUTING] task=coding cost=paid '
        'provider=private-provider decision=attempt reason=dispatch',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [CLOUD_ROUTING] task=coding cost=paid provider=openAi '
        'decision=failure reason=secret-error',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [CLOUD_ROUTING] task=coding cost=paid provider=openAi '
        'decision=attempt reason=dispatch prompt=private',
      ),
      isNull,
    );
  });

  test('exports first-token extension metrics without session identity', () {
    final line = publicLogProjection(
      '$time [FIRST_TOKEN_DEADLINE_EXTENDED] '
      'session=private-review-session elapsed_ms=51000 '
      'soft_timeout_ms=45000 hard_timeout_ms=90000 '
      'decode_baseline=4 decode_current=10 reason=native_decode_progress',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'FIRST_TOKEN_DEADLINE_EXTENDED',
        'elapsed_ms': 51000,
        'soft_timeout_ms': 45000,
        'hard_timeout_ms': 90000,
        'decode_baseline': 4,
        'decode_current': 10,
        'reason': 'native_decode_progress',
      },
    );
    expect(line, isNot(contains('private-review-session')));
  });

  test('rejects malformed first-token extension telemetry', () {
    expect(
      publicLogProjection(
        '$time [FIRST_TOKEN_DEADLINE_EXTENDED] '
        'session=private elapsed_ms=51000 soft_timeout_ms=45000 '
        'hard_timeout_ms=90000 decode_baseline=4 decode_current=10 '
        'reason=private',
      ),
      isNull,
    );
  });

  test('exports terminal outcome without session or response contents', () {
    final success = publicLogProjection(
      '$time [FINAL_RESPONSE] [FINAL_RESPONSE] session=default attempt=1 '
      'isFinal=true isError=false text_len=152',
    );
    final failure = publicLogProjection(
      '$time [FINAL_RESPONSE] [FINAL_RESPONSE] session=private-session attempt=2 '
      'isFinal=true isError=true text_len=0',
    );

    expect(
      jsonDecode(success!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'FINAL_RESPONSE_SUCCESS',
        'is_final': true,
        'text_len': 152,
      },
    );
    expect(
      jsonDecode(failure!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'FINAL_RESPONSE_ERROR',
        'is_final': true,
        'text_len': 0,
      },
    );
    expect(success, isNot(contains('session')));
    expect(failure, isNot(contains('private-session')));
  });

  test('does not mislabel an intermediate response chunk as success', () {
    expect(
      publicLogProjection(
        '$time [FINAL_RESPONSE] [FINAL_RESPONSE] session=default attempt=1 '
        'isFinal=false isError=false text_len=12',
      ),
      isNull,
    );
  });
  test('exports safe bounded Cantiere Engineer prompt metrics', () {
    final line = publicLogProjection(
      '$time [WORKSHOP_ENGINEER_PROMPT] '
      'request=private-project-id compact=true chars=1432 '
      'workspace_files=3 architect_chars=600',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'WORKSHOP_ENGINEER_PROMPT',
        'compact': true,
        'chars': 1432,
        'workspace_files': 3,
        'architect_chars': 600,
      },
    );
    expect(line, isNot(contains('private-project-id')));
  });

  test('exports Engineer retry outcome without request or execution IDs', () {
    final line = publicLogProjection(
      '$time [WORKSHOP_ENGINEER_RETRY] '
      'request=private-request execution=private-execution '
      'attempt=2 terminal=failed',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'WORKSHOP_ENGINEER_RETRY',
        'attempt': 2,
        'terminal': 'failed',
      },
    );
    expect(line, isNot(contains('private-request')));
    expect(line, isNot(contains('private-execution')));
  });

  test('rejects malformed Cantiere Engineer telemetry', () {
    expect(
      publicLogProjection(
        '$time [WORKSHOP_ENGINEER_PROMPT] '
        'request=req compact=true chars=10 workspace_files=1 '
        'architect_chars=10 prompt=private',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [WORKSHOP_ENGINEER_RETRY] '
        'request=req attempt=2 terminal=secret',
      ),
      isNull,
    );
  });

  test('exports current Engineer retry reason without private IDs', () {
    final line = publicLogProjection(
      '$time [WORKSHOP_ENGINEER_RETRY] request=private-request '
      'execution=private-execution attempt=2 reason=malformed_output '
      'terminal=success chars=731',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'WORKSHOP_ENGINEER_RETRY',
        'attempt': 2,
        'reason': 'malformed_output',
        'terminal': 'success',
        'chars': 731,
      },
    );
    expect(line, isNot(contains('private-request')));
    expect(line, isNot(contains('private-execution')));
  });

  test('exports bounded Engineer memory-pressure retry reason', () {
    final line = publicLogProjection(
      '$time [WORKSHOP_ENGINEER_RETRY] request=private-request '
      'execution=private-execution attempt=2 reason=memory_pressure '
      'terminal=failed',
    );

    expect(
      jsonDecode(line!),
      <String, dynamic>{
        'time': '2026-09-06T02:57:18.238076',
        'event': 'WORKSHOP_ENGINEER_RETRY',
        'attempt': 2,
        'reason': 'memory_pressure',
        'terminal': 'failed',
      },
    );
    expect(line, isNot(contains('private-request')));
    expect(line, isNot(contains('private-execution')));
  });

  test('exports Engineer prompt-budget recovery metrics without private IDs',
      () {
    final retry = publicLogProjection('$time [WORKSHOP_ENGINEER_RETRY] '
        'request=private-request execution=private-execution attempt=2 '
        'reason=prompt_budget terminal=failed');
    final decoded = jsonDecode(retry!) as Map<String, dynamic>;
    expect(decoded['reason'], 'prompt_budget');
    expect(decoded['attempt'], 2);
    expect(retry, isNot(contains('private')));
    final prompt = publicLogProjection('$time [WORKSHOP_ENGINEER_PROMPT] '
        'request=private-request compact=true chars=3300 workspace_files=1 '
        'replaceable_targets=2 architect_chars=900');
    final metrics = jsonDecode(prompt!) as Map<String, dynamic>;
    expect(metrics['replaceable_targets'], 2);
    expect(metrics['architect_chars'], 900);
    expect(prompt, isNot(contains('private')));
    expect(
        publicLogProjection('$time [WORKSHOP_ENGINEER_RETRY] '
            'request=req attempt=2 reason=prompt_budget terminal=failed prompt=private'),
        isNull);
  });

  test('exports only closed planner metrics and JSON recovery categories', () {
    const events = <String, Map<String, Object>>{
      '[WORKSHOP_PLANNER_PROMPT] attempt=2 build_repair=true chars=3210':
          <String, Object>{'attempt': 2, 'build_repair': true, 'chars': 3210},
      '[WORKSHOP_PLANNER_OUTPUT] attempt=2 terminal=success chars=512':
          <String, Object>{'attempt': 2, 'terminal': 'success', 'chars': 512},
      '[WORKSHOP_PLANNER_JSON] recovery=trailing_comma': <String, Object>{
        'recovery': 'trailing_comma'
      },
      '[WORKSHOP_PLANNER_JSON] recovery=single_object': <String, Object>{
        'recovery': 'single_object'
      },
      '[WORKSHOP_PLANNER_JSON] rejected=ambiguous_objects': <String, Object>{
        'rejected': 'ambiguous_objects'
      },
      '[WORKSHOP_PLANNER_JSON] rejected=incomplete_json': <String, Object>{
        'rejected': 'incomplete_json'
      },
      '[WORKSHOP_PLANNER_JSON] rejected=invalid_json': <String, Object>{
        'rejected': 'invalid_json'
      },
    };
    for (final entry in events.entries) {
      final projected = publicLogProjection('$time ${entry.key}');
      final decoded = jsonDecode(projected!) as Map<String, dynamic>;
      for (final field in entry.value.entries) {
        expect(decoded[field.key], field.value);
      }
      expect(publicLogProjection('$time ${entry.key} raw=private'), isNull);
    }
    for (final payload in <String>[
      '[WORKSHOP_PLANNER_PROMPT] attempt=3 build_repair=true chars=200',
      '[WORKSHOP_PLANNER_OUTPUT] attempt=2 terminal=private chars=20',
      '[WORKSHOP_PLANNER_JSON] recovery=private',
      '[WORKSHOP_PLANNER_JSON] rejected=invalid_json\nprivate output',
    ]) {
      expect(publicLogProjection('$time $payload'), isNull);
    }
  });

  test('exports bounded Reviewer and Validation telemetry', () {
    final reviewPrompt = publicLogProjection(
      '$time [WORKSHOP_REVIEW_PROMPT] compact=false chars=2150 '
      'files=1 plan_chars=680',
    );
    final reviewRetry = publicLogProjection(
      '$time [WORKSHOP_REVIEW_RETRY] attempt=2 terminal=failed chars=0',
    );
    final reviewVerdict = publicLogProjection(
      '$time [WORKSHOP_REVIEW_VERDICT] approved=false summary_chars=42 '
      'findings=1 warnings=0',
    );
    final validationVerdict = publicLogProjection(
      '$time [WORKSHOP_VALIDATION_VERDICT] valid=true summary_chars=33 '
      'checks=2 warnings=1',
    );
    final repair = publicLogProjection(
      '$time [WORKSHOP_GATE_REPAIR] source=review attempt=1 '
      'summary_chars=42 issues=1 warnings=0',
    );

    expect(jsonDecode(reviewPrompt!)['event'], 'WORKSHOP_REVIEW_PROMPT');
    expect(jsonDecode(reviewPrompt)['files'], 1);
    expect(jsonDecode(reviewRetry!)['terminal'], 'failed');
    expect(jsonDecode(reviewVerdict!)['approved'], isFalse);
    expect(jsonDecode(reviewVerdict)['findings'], 1);
    expect(jsonDecode(validationVerdict!)['valid'], isTrue);
    expect(jsonDecode(validationVerdict)['checks'], 2);
    expect(jsonDecode(repair!)['source'], 'review');
    expect(jsonDecode(repair)['attempt'], 1);
  });

  test('exports current batch Reviewer telemetry with closed fields', () {
    final events = <String, Map<String, Object>>{
      '[WORKSHOP_REVIEW_PROMPT] compact=true batch=1/2 chars=1800 '
          'files=2 coverage=abcd0123 plan_chars=900': {
        'compact': true,
        'batch': 1,
        'batches': 2,
        'chars': 1800,
        'files': 2,
        'coverage': 'abcd0123',
        'plan_chars': 900,
      },
      '[WORKSHOP_REVIEW_RETRY] batch=1/2 attempt=2 '
          'reason=malformed_output terminal=success chars=3': {
        'batch': 1,
        'batches': 2,
        'attempt': 2,
        'reason': 'malformed_output',
        'terminal': 'success',
        'chars': 3,
      },
      '[WORKSHOP_REVIEW_JSON] batch=1/2 rejected=invalid_verdict chars=3': {
        'batch': 1,
        'batches': 2,
        'rejected': 'invalid_verdict',
        'chars': 3,
      },
      '[WORKSHOP_REVIEW_BATCH_VERDICT] batch=1/2 approved=true '
          'files=2 coverage=abcd0123': {
        'batch': 1,
        'batches': 2,
        'approved': true,
        'files': 2,
        'coverage': 'abcd0123',
      },
      '[WORKSHOP_REVIEW_VERDICT] approved=true files=3 batches=2 '
          'coverage=abcd0123 findings=0 warnings=1': {
        'approved': true,
        'files': 3,
        'batches': 2,
        'coverage': 'abcd0123',
        'findings': 0,
        'warnings': 1,
      },
    };
    for (final entry in events.entries) {
      final projected = jsonDecode(publicLogProjection('$time ${entry.key}')!);
      for (final field in entry.value.entries) {
        expect(projected[field.key], field.value, reason: entry.key);
      }
      expect(publicLogProjection('$time ${entry.key} raw=private'), isNull);
      expect(publicLogProjection('$time ${entry.key}\nprivate'), isNull);
    }
    expect(
        publicLogProjection('$time [WORKSHOP_REVIEW_JSON] '
            'batch=1/2 rejected=private chars=3'),
        isNull);
  });

  test('rejects extended Reviewer telemetry that could carry private text', () {
    expect(
      publicLogProjection(
        '$time [WORKSHOP_REVIEW_VERDICT] approved=false summary_chars=42 '
        'findings=1 warnings=0 summary=private',
      ),
      isNull,
    );
    expect(
      publicLogProjection(
        '$time [WORKSHOP_GATE_REPAIR] source=review attempt=1 '
        'summary_chars=42 issues=1 warnings=0 feedback=private',
      ),
      isNull,
    );
  });

  test('exports closed physical Cantiere acceptance telemetry', () {
    final line = publicLogProjection(
      '$time [WORKSHOP_DEVICE_ACCEPTANCE] '
      'status=passed failure_stage=none completed_tasks=3 total_tasks=3 '
      'install_attempted=true installer_opened=true app_opened=true '
      'host_commit=${List<String>.filled(40, 'a').join()} '
      'artifact_sha=${List<String>.filled(64, 'b').join()}',
    );

    final decoded = jsonDecode(line!);
    expect(decoded['event'], 'WORKSHOP_DEVICE_ACCEPTANCE');
    expect(decoded['status'], 'passed');
    expect(decoded['failure_stage'], 'none');
    expect(decoded['completed_tasks'], 3);
    expect(decoded['installer_opened'], isTrue);
    expect(
      decoded['host_commit'],
      List<String>.filled(40, 'a').join(),
    );
    expect(
      decoded['artifact_sha'],
      List<String>.filled(64, 'b').join(),
    );
  });

  test('rejects physical acceptance telemetry with appended private text', () {
    expect(
      publicLogProjection(
        '$time [WORKSHOP_DEVICE_ACCEPTANCE] '
        'status=failed failure_stage=modelRuntime '
        'completed_tasks=1 total_tasks=3 install_attempted=false '
        'installer_opened=false app_opened=unknown '
        'host_commit=unknown artifact_sha=none prompt=private',
      ),
      isNull,
    );
  });

  test('exports TTS worker lifecycle without arbitrary payload', () {
    final line = publicLogProjection(
      '$time [VOICE_ENGINE] [TTS_WORKER_BEGIN] '
      'generation=9 secret=ghp_private /data/user/private',
    );
    expect(
      jsonDecode(line!),
      {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'TTS_WORKER_BEGIN',
      },
    );
    expect(line, isNot(contains('private')));
    expect(line, isNot(contains('generation')));
  });

  test('exports only closed TTS failure reasons', () {
    final known = publicLogProjection(
        '$time [VOICE_ENGINE] [TTS_FAIL] reason=non_finite_pcm');
    expect(jsonDecode(known!)['error'], 'non_finite_pcm');
    final private = publicLogProjection(
        '$time [VOICE_ENGINE] [TTS_FAIL] reason=private-secret');
    expect(private, isNot(contains('private-secret')));
  });

  group('Diagnostics #114 stall and terminal public projection', () {
    test('first token receipt strips private session from duplicated tags', () {
      final line = publicLogProjection(
        '$time [STALL] [STALL] reason=first_token_timeout elapsed_ms=90321 '
        'no_token_produced=true session=private-identifier',
      );
      expect(jsonDecode(line!), {
        'time': '2026-09-06T02:57:18.238076',
        'event': 'STALL',
        'reason': 'first_token_timeout',
        'elapsed_ms': 90321,
        'no_token_produced': true,
      });
      expect(line, isNot(contains('private-identifier')));
    });

    test('no-progress receipt retains token count and both durations', () {
      final line = publicLogProjection(
        '$time [STALL] reason=no_progress_timeout generated_tokens=3 '
        'elapsed_ms=94000 since_last_token_ms=35000 session=secret',
      );
      final row = jsonDecode(line!) as Map<String, dynamic>;
      expect(row['reason'], 'no_progress_timeout');
      expect(row['generated_tokens'], 3);
      expect(row['elapsed_ms'], 94000);
      expect(row['since_last_token_ms'], 35000);
      expect(row.containsKey('complete'), isFalse);
      expect(line, isNot(contains('secret')));
    });

    test('polling stall has a bounded idle count', () {
      final row = jsonDecode(publicLogProjection(
        '$time [STALL] reason=poll_loop_watchdog idle_polls=30 '
        'generated_tokens=2 elapsed_ms=60000 session=private',
      )!) as Map<String, dynamic>;
      expect(row['idle_polls'], 30);
      expect(row['generated_tokens'], 2);
      expect(row.containsKey('session'), isFalse);
    });

    test('terminal formats retain only actual producer evidence', () {
      final cases = <String, Map<String, dynamic>>{
        'state=stalled reason=first_token_timeout elapsed_ms=91000 '
            'no_token_produced=true': {
          'state': 'stalled', 'reason': 'first_token_timeout',
          'elapsed_ms': 91000, 'no_token_produced': true,
        },
        'state=stalled reason=no_progress_timeout generated_tokens=3 '
            'elapsed_ms=94000 since_last_token_ms=35000': {
          'state': 'stalled', 'reason': 'no_progress_timeout',
          'generated_tokens': 3, 'elapsed_ms': 94000,
          'since_last_token_ms': 35000,
        },
        'state=stalled reason=poll_loop_watchdog idle_polls=8 '
            'generated_tokens=2 elapsed_ms=40000': {
          'state': 'stalled', 'reason': 'poll_loop_watchdog',
          'idle_polls': 8, 'generated_tokens': 2, 'elapsed_ms': 40000,
        },
        'state=success generated_tokens=12 elapsed_ms=3000': {
          'state': 'success', 'generated_tokens': 12, 'elapsed_ms': 3000,
        },
        'state=cancelled generated_tokens=2 elapsed_ms=5000': {
          'state': 'cancelled', 'generated_tokens': 2, 'elapsed_ms': 5000,
        },
        'state=failed reason=repeated_token_loop generated_tokens=4 '
            'elapsed_ms=9000': {
          'state': 'failed', 'reason': 'repeated_token_loop',
          'generated_tokens': 4, 'elapsed_ms': 9000,
        },
      };
      for (final entry in cases.entries) {
        final row = jsonDecode(publicLogProjection(
          '$time [TERMINAL_STATE] [TERMINAL_STATE] ' + entry.key,
        )!) as Map<String, dynamic>;
        expect(row['event'], 'TERMINAL_STATE');
        for (final field in entry.value.entries) {
          expect(row[field.key], field.value);
        }
        expect(row.containsKey('complete'), isFalse);
      }
    });

    test('historical event-only records never fabricate telemetry', () {
      for (final event in ['STALL', 'TERMINAL_STATE']) {
        expect(jsonDecode(publicLogProjection('$time [$event]')!), {
          'time': '2026-09-06T02:57:18.238076', 'event': event,
        });
      }
    });

    test('unknown and sensitive variants preserve only event identity', () {
      const invalid = <String>[
        '[STALL] reason=private generated_tokens=3 elapsed_ms=40 '
            'since_last_token_ms=3 session=private',
        '[STALL] reason=no_progress_timeout generated_tokens=-1 '
            'elapsed_ms=40 since_last_token_ms=3 session=private',
        '[STALL] reason=no_progress_timeout generated_tokens=999999999999 '
            'elapsed_ms=40 since_last_token_ms=3 session=private',
        '[STALL] reason=no_progress_timeout generated_tokens=3 '
            'elapsed_ms=40 since_last_token_ms=3 session=private '
            'response=secret',
        '[STALL] reason=first_token_timeout elapsed_ms=30 '
            'no_token_produced=false session=private',
        '[STALL] reason=first_token_timeout elapsed_ms=30 '
            'no_token_produced=true session=private prompt=secret',
        '[TERMINAL_STATE] state=stalled reason=no_progress_timeout '
            'generated_tokens=3 elapsed_ms=40 since_last_token_ms=3 '
            'path=/private',
        '[TERMINAL_STATE] state=success generated_tokens=4 elapsed_ms=20 '
            'response=secret',
        '[TERMINAL_STATE] state=native_error generated_tokens=1 '
            'elapsed_ms=30 error=secret',
        '[TERMINAL_STATE] state=failed reason=token_decode_exception '
            'generated_tokens=2 error=private',
        '[TERMINAL_STATE] state=success generated_tokens=NaN elapsed_ms=20',
      ];
      for (final value in invalid) {
        final row = jsonDecode(publicLogProjection('$time $value')!)
            as Map<String, dynamic>;
        expect(row.keys, containsAllInOrder(<String>['time', 'event']));
        expect(row, hasLength(2));
        expect(row.values.join(' '), isNot(contains('private')));
        expect(row.values.join(' '), isNot(contains('secret')));
      }
    });

    test('existing unhandled terminal producers retain event-only telemetry', () {
      const variants = <String>[
        '[TERMINAL_STATE] state=modelMissing reason=missing_path_or_id',
        '[TERMINAL_STATE] state=ffiMissing reason=library_load_failed',
        '[TERMINAL_STATE] state=timedOut reason=first_token_timeout '
            'scope=verification elapsed_ms=90000',
      ];
      for (final value in variants) {
        expect(jsonDecode(publicLogProjection('$time $value')!), <String, dynamic>{
          'time': '2026-09-06T02:57:18.238076',
          'event': 'TERMINAL_STATE',
        });
      }
    });
  });
}
