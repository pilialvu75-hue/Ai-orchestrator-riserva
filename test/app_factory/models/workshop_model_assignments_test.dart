import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_assignments.dart';
import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_factory.dart';

void main() {
  const preferencesKey = 'workshop.model.assignments.v1';

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('WorkshopModelAssignments persistence', () {
    test('save and load preserve a valid Workshop configuration', () async {
      final custom = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.defaults,
        AppAiRole.reviewer,
        'qwen2_5_3b_instruct',
      );

      await WorkshopModelAssignments.save(custom);

      final loaded = await WorkshopModelAssignments.load();

      expect(loaded, equals(custom));
    });

    test('reset restores Workshop defaults', () async {
      final custom = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.defaults,
        AppAiRole.engineer,
        'qwen2_5_3b_instruct',
      );

      await WorkshopModelAssignments.save(custom);
      await WorkshopModelAssignments.reset();

      final loaded = await WorkshopModelAssignments.load();

      expect(
        loaded,
        equals(
          WorkshopModelAssignments.defaultsForPlatform(defaultTargetPlatform),
        ),
      );
    });

    test('invalid persisted assignment falls back to defaults', () async {
      final invalid = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.defaults,
        AppAiRole.architect,
        'missing_workshop_model',
      );

      SharedPreferences.setMockInitialValues(
        <String, Object>{
          preferencesKey: jsonEncode(
            invalid
                .map((assignment) => assignment.toJson())
                .toList(growable: false),
          ),
        },
      );

      final loaded = await WorkshopModelAssignments.load();

      expect(
        loaded,
        equals(
          WorkshopModelAssignments.defaultsForPlatform(defaultTargetPlatform),
        ),
      );
    });

    test('Assistant role cannot be assigned inside Workshop', () {
      expect(
        () => WorkshopModelAssignments.withAssignment(
          WorkshopModelAssignments.defaults,
          AppAiRole.assistantOrchestrator,
          'phi3_5_mini',
        ),
        throwsArgumentError,
      );
    });
  });

  group('Android Workshop fallback safety', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    for (final payload in <String>['{}', '[null]', '[1]', 'invalid JSON']) {
      test('invalid stored shape uses Android defaults: $payload', () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          preferencesKey: payload,
        });
        expect(await WorkshopModelAssignments.load(),
            WorkshopModelAssignments.androidDefaults);
      });
    }

    test('implicit lookup uses Android defaults for each role', () {
      for (final role in WorkshopModelAssignments.workshopRoles) {
        expect(WorkshopModelAssignments.modelIdFor(role),
            'qwen2_5_3b_instruct');
      }
    });

    test('explicit assignments are not replaced by platform defaults', () {
      expect(
        WorkshopModelAssignments.modelIdFor(
          AppAiRole.architect,
          assignments: WorkshopModelAssignments.defaults,
        ),
        'qwen2_5_coder_7b_instruct',
      );
    });

    test('valid custom assignments are preserved on Android', () async {
      final custom = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.androidDefaults,
        AppAiRole.engineer,
        'deepseek_coder_6_7b_instruct',
      );
      await WorkshopModelAssignments.save(custom);
      expect(await WorkshopModelAssignments.load(), custom);
    });
  });

  group('WorkshopModelAssignments platform defaults', () {
    test('Android defaults keep all Workshop roles on the phone-safe Qwen 3B',
        () {
      final assignments = WorkshopModelAssignments.defaultsForPlatform(
        TargetPlatform.android,
      );

      expect(assignments, hasLength(4));
      for (final role in WorkshopModelAssignments.workshopRoles) {
        expect(
          WorkshopModelAssignments.modelIdFor(
            role,
            assignments: assignments,
          ),
          'qwen2_5_3b_instruct',
        );
      }
    });

    test('desktop defaults preserve the dedicated role configuration', () {
      final assignments = WorkshopModelAssignments.defaultsForPlatform(
        TargetPlatform.linux,
      );

      expect(assignments, equals(WorkshopModelAssignments.defaults));
      expect(
        WorkshopModelAssignments.modelIdFor(
          AppAiRole.architect,
          assignments: assignments,
        ),
        'qwen2_5_coder_7b_instruct',
      );
    });
  });

  group('WorkshopFactory model assignment routing', () {
    test('uses the supplied assignment for the requested Workshop role', () {
      final custom = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.defaults,
        AppAiRole.architect,
        'qwen2_5_3b_instruct',
      );

      final modelId = WorkshopFactory.resolveWorkshopModelId(
        role: AppAiRole.architect,
        assignments: custom,
      );

      expect(modelId, 'qwen2_5_3b_instruct');
    });

    test('rejects the Assistant role at the Workshop factory boundary', () {
      expect(
        () => WorkshopFactory.resolveWorkshopModelId(
          role: AppAiRole.assistantOrchestrator,
          assignments: WorkshopModelAssignments.defaults,
        ),
        throwsStateError,
      );
    });
  });
}
