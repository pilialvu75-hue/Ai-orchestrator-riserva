import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_comparison.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> response() => {
      'operation': 'core_evidence_exports_compare',
      'result': {
        'counts': {
          'left': 3,
          'right': 4,
          'added': 2,
          'removed': 1,
          'changed': 1,
          'unchanged': 1,
          'tampered': 1,
        },
        'integrity': {
          'failing': [
            {'integrity': 'tampered', 'key': 'private text'},
          ],
        },
      },
    };

void main() {
  test('delegates exactly to the existing Craft comparison operation', () {
    final args = WorkshopCraftComparison.arguments(
      'a file with spaces.json',
      'file "quoted".json',
    );
    expect(args.take(3), [
      '--deep', 'core-evidence-exports-compare', '--json',
    ]);
    expect(jsonDecode(args.last), {
      'older_bundle': 'a file with spaces.json',
      'newer_bundle': 'file "quoted".json',
      'keep_pairs': false,
    });
    expect(args, isNot(contains('--allow-run')));
  });

  test('extracts counts, not private records or certification', () {
    final result = WorkshopCraftComparison.parse(
      utf8.encode(jsonEncode(response())),
    );
    expect(result.older, 3);
    expect(result.newer, 4);
    expect(result.added, 2);
    expect(result.changed, 1);
    expect(result.unchanged, 1);
    expect(result.tampered, 1);
    expect(result.integrityFailures, 1);
    expect(result.canCertifyBuild, isFalse);
  });

  test('rejects invalid counts, errors and missing integrity information', () {
    final invalid = response();
    (invalid['result']['counts'] as Map)['unchanged'] = 99;
    expect(
      () => WorkshopCraftComparison.parse(utf8.encode(jsonEncode(invalid))),
      throwsFormatException,
    );
    final noIntegrity = response();
    (noIntegrity['result'] as Map).remove('integrity');
    expect(
      () => WorkshopCraftComparison.parse(
        utf8.encode(jsonEncode(noIntegrity)),
      ),
      throwsFormatException,
    );
    expect(
      () => WorkshopCraftComparison.parse(
        utf8.encode('{"error":{"code":"engine_missing"}}'),
      ),
      throwsFormatException,
    );
  });
}
