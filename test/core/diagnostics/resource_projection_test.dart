import 'dart:convert';

import 'package:ai_orchestrator/core/diagnostics/public_log_projection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resource profiles export current and historical device budgets', () {
    const prefix = '[2026-09-26T23:30:00.000] [RESOURCE_PROFILE] ';
    for (final reason in ['pressure', 'phi_conservative', 'baseline',
        'device_memory_budget', 'device_memory_conservative',
        'phi_memory_recovery']) {
      final line = '${prefix}reason=$reason n_ctx=2048 n_batch=128 n_ubatch=32';
      final data = jsonDecode(publicLogProjection(line)!);
      expect(data['reason'], reason);
      expect(data['n_ctx'], 2048);
      expect(data['n_batch'], 128);
      expect(data['n_ubatch'], 32);
      expect(publicLogProjection('$line prompt=private'), isNull);
    }
    expect(publicLogProjection('${prefix}reason=private n_ctx=2048 n_batch=128 n_ubatch=32'), isNull);
    expect(publicLogProjection('${prefix}reason=device_memory_conservative n_ctx=secret n_batch=128 n_ubatch=32'), isNull);
  });

  test('timing export preserves numeric latency and model without response text', () {
    const line = '[2026-09-20T22:57:23.000] [INFERENCE_TIMING] model=phi3_5_mini mode=local attempt=1 first_content_ms=22440 total_ms=24253 reported_tokens=13 text_chunks=13 outcome=success';
    final data = jsonDecode(publicLogProjection(line)!);
    expect(data['first_content_ms'], 22440);
    expect(data['model'], 'phi3_5_mini');
    expect(publicLogProjection('$line response=private'), isNull);
  });

  test('matched thread geometry export is closed numeric and not inference completion', () {
    const p = '[2026-09-20T14:45:17.000] [NATIVE_MATCHED_PREFILL_GEOMETRY] ';
    const exact = 'requested_gpu_layers=50 selected_gpu_layers=5 actual_gpu_layers=5 '
      'threads=4 batch_threads=4 n_ctx=1536 n_batch=128 n_ubatch=16';
    final data = jsonDecode(publicLogProjection('$p$exact')!);
    expect(data['event'], 'NATIVE_MATCHED_PREFILL_GEOMETRY');
    expect(data['actual_gpu_layers'], 5);
    expect(data['threads'], 4);
    expect(data['batch_threads'], 4);
    expect(data['n_ctx'], 1536);
    expect(data.containsKey('outcome'), isFalse);
    for (final bad in [
      exact.replaceFirst('threads=4', 'threads=6'),
      exact.replaceFirst('actual_gpu_layers=5', 'actual_gpu_layers=6'),
      exact.replaceFirst('n_ubatch=16', 'n_ubatch=32'),
      '$exact model_path=private',
      '$exact\n',
    ]) {
      expect(publicLogProjection('$p$bad'), isNull);
    }
  });

  test('native prefill export only accepts coherent numeric receipts', () {
    const p = '[2026-09-20T14:45:17.000] [NATIVE_PREFILL_TIMING] ';
    const cold = 'first_token_ms=1200 prompt_tokens=128 reused_tokens=0 '
      'prefilled_tokens=128 prefill_ms=1000 decode_calls=3 gpu_layers=7 '
      'n_ctx=1536 n_batch=64 n_ubatch=16';
    final data = jsonDecode(publicLogProjection('$p$cold')!);
    expect(data['first_token_ms'], 1200);
    expect(data['prompt_tokens'], 128);
    expect(data['reused_tokens'], 0);
    expect(data['prefilled_tokens'], 128);
    expect(data['gpu_layers'], 7);
    expect(data['n_ubatch'], 16);
    expect(data.containsKey('prefill_decode_count'), isFalse);
    const aggregate = ' prefill_decode_count=2 prefill_decode_total_us=800000 '
      'prefill_decode_max_us=500000';
    final measured = jsonDecode(publicLogProjection('$p$cold$aggregate')!);
    expect(measured['prefill_decode_count'], 2);
    expect(measured['prefill_decode_total_us'], 800000);
    expect(measured['prefill_decode_max_us'], 500000);
    for (final bad in [
      aggregate.replaceFirst('count=2', 'count=3'),
      aggregate.replaceFirst('800000', '1001000'),
      aggregate.replaceFirst('500000', '900000'),
      aggregate.replaceFirst('500000', '300000'),
      '$aggregate private=value',
    ]) {
      expect(publicLogProjection('$p$cold$bad'), isNull);
    }
    final warm = cold.replaceFirst('reused_tokens=0 prefilled_tokens=128',
      'reused_tokens=96 prefilled_tokens=32');
    expect(jsonDecode(publicLogProjection('$p$warm')!)['reused_tokens'], 96);
    final unknown = cold.replaceFirst(
      'prompt_tokens=128 reused_tokens=0 prefilled_tokens=128',
      'prompt_tokens=-1 reused_tokens=-1 prefilled_tokens=128');
    expect(jsonDecode(publicLogProjection('$p$unknown')!)['prompt_tokens'], -1);
    expect(publicLogProjection('$p$cold prompt=private'), isNull);
    expect(publicLogProjection('${p}session=private $cold'), isNull);
    expect(publicLogProjection('$p${cold.replaceFirst('prompt_tokens=128', 'prompt_tokens=129')}'), isNull);
    expect(publicLogProjection('$p${cold.replaceFirst('reused_tokens=0', 'reused_tokens=-2')}'), isNull);
    expect(publicLogProjection('$p${cold.replaceFirst('reused_tokens=0', 'reused_tokens=9223372036854775807')}'), isNull);
  });

  const prefix = '[2026-09-20T14:45:17.000] [RESOURCE_SAMPLE] ';
  const payload =
      'available_bytes=123 rss_bytes=456 native_heap_bytes=-1 '
      'battery_temp_decic=347 critical=false phase=loading '
      'gpu_layers=0 decode_calls=0 prefill_ms=89';
  test('resource diagnostics preserve numeric facts without prompt data', () {
    final json = jsonDecode(publicLogProjection('$prefix$payload')!);
    expect(json['gpu_layers'], 0);
    expect(json['native_heap_bytes'], -1);
    expect(json['battery_temp_decic'], 347);
    expect(json['prefill_ms'], 89);
    expect(publicLogProjection('$prefix$payload prompt=private'), isNull);
    expect(
      publicLogProjection(
        '$prefix${payload.replaceFirst('phase=loading', 'phase=private')}',
      ),
      isNull,
    );
  });
  test('extended samples export thresholds pressure and native profile safely',
      () {
    const suffix =
        ' total_bytes=8000 threshold_bytes=500 pressure=high low_memory=false trim_level=10 n_ctx=2048 n_batch=128 n_ubatch=32';
    final exported = jsonDecode(publicLogProjection('$prefix$payload$suffix')!);
    expect(exported['total_bytes'], 8000);
    expect(exported['threshold_bytes'], 500);
    expect(exported['pressure'], 'high');
    expect(exported['n_ubatch'], 32);
    expect(
        publicLogProjection('$prefix$payload$suffix prompt=private'), isNull);
    expect(
        publicLogProjection(
            '$prefix$payload${suffix.replaceFirst('pressure=high', 'pressure=secret')}'),
        isNull);
  });
  test('guard export uses closed action vocabulary', () {
    const p = '[2026-09-20T14:45:17.000] [RESOURCE_GUARD] ';
    expect(
      publicLogProjection('${p}action=cancel reason=critical_memory'),
      isNotNull,
    );
    expect(
      publicLogProjection('${p}action=upload reason=critical_memory'),
      isNull,
    );
  });

  test('prefill timeout export is strictly numeric and rejects stale progress', () {
    const p = '[2026-09-20T14:45:17.000] [NATIVE_PREFILL_TIMEOUT] ';
    const receipt = 'wait_ms=90001 prompt_tokens=785 decode_baseline=4 '
      'decode_current=12 gpu_layers=10 n_ctx=1536 n_batch=64 n_ubatch=16';
    final data = jsonDecode(publicLogProjection('$p$receipt')!);
    expect(data['wait_ms'], 90001);
    expect(data['prompt_tokens'], 785);
    expect(data['decode_baseline'], 4);
    expect(data['decode_current'], 12);
    expect(data['n_ctx'], 1536);
    expect(data.containsKey('prefilled_tokens'), isFalse);
    expect(data.containsKey('prefill_ms'), isFalse);
    expect(data.containsKey('session'), isFalse);
    const unknown = 'wait_ms=90001 prompt_tokens=785 decode_baseline=-1 '
      'decode_current=-1 gpu_layers=-1 n_ctx=-1 n_batch=-1 n_ubatch=-1';
    expect(jsonDecode(publicLogProjection('$p$unknown')!)['decode_current'], -1);
    for (final invalid in [
      '$receipt prompt=private', '$receipt session=private',
      '$receipt decode_current=13',
      receipt.replaceFirst('decode_current=12', 'decode_current=3'),
      receipt.replaceFirst('prompt_tokens=785', 'prompt_tokens=1537'),
      receipt.replaceFirst('decode_current=12', 'decode_current=-2'),
      receipt.replaceFirst('decode_current=12', 'decode_current=9223372036854775807'),
      receipt.replaceFirst('n_batch=64', 'n_batch=0'),
      receipt.replaceFirst('n_batch=64', 'n_batch=2048'),
      receipt.replaceFirst('n_ubatch=16', 'n_ubatch=128'),
    ]) {
      expect(publicLogProjection('$p$invalid'), isNull);
    }
  });
}
