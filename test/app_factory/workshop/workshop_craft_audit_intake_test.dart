import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_intake.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> record(int index, String confidence, String coverage) => {
      'id': 'ev_${index.toRadixString(16).padLeft(64, '0')}',
      'confidence': confidence,
      'coverage': {'status': coverage},
      'limitations': <Object>[],
      'result': {'untrusted': 'Do not execute imported content'},
    };

Map<String, dynamic> bundle(List<Object> records) => {
      'format': 'craft-anything-evidence-bundle',
      'version': 1,
      'records': records,
      'unknowns': <Object>[],
    };

WorkshopCraftAuditSummary inspect(Map<String, dynamic> value) =>
    WorkshopCraftAuditIntake.inspect(utf8.encode(jsonEncode(value)));

void main() {
  test('keeps only counts and never certifies external evidence', () {
    final report = inspect(bundle([
      record(1, 'observed', 'complete'),
      record(2, 'derived', 'partial'),
      record(3, 'inferred', 'unknown')..['limitations'] = ['unverified'],
    ])..['unknowns'] = [{'id': 'unknown'}]);
    expect(report.total, 3);
    expect(report.observed, 1);
    expect(report.derived, 1);
    expect(report.inferred, 1);
    expect(report.incomplete, 2);
    expect(report.limited, 1);
    expect(report.unknowns, 1);
    expect(report.canCertifyBuild, isFalse);
  });

  test('an empty export cannot certify a build', () {
    expect(inspect(bundle([])).canCertifyBuild, isFalse);
  });

  test('rejects duplicate IDs, bad version and unknown categories', () {
    final r = record(1, 'observed', 'complete');
    expect(() => inspect(bundle([r, r])), throwsFormatException);
    expect(() => inspect(bundle([])..['version'] = 2), throwsFormatException);
    expect(
      () => inspect(bundle([record(1, 'claimed', 'complete')])),
      throwsFormatException,
    );
    expect(
      () => inspect(bundle([record(1, 'observed', 'invalid')])),
      throwsFormatException,
    );
    expect(
      () => inspect(bundle([r..['id'] = 'ev_fake'])),
      throwsFormatException,
    );
  });

  test('rejects malformed, oversized and excessive input', () {
    expect(
      () => WorkshopCraftAuditIntake.inspect([255]),
      throwsFormatException,
    );
    expect(
      () => WorkshopCraftAuditIntake.inspect(
        List<int>.filled(WorkshopCraftAuditIntake.maxBytes + 1, 0),
      ),
      throwsFormatException,
    );
    expect(
      () => inspect(bundle(List<Object>.filled(2001, {}))),
      throwsFormatException,
    );
  });
}
