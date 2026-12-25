import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_dashboard_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_execution_controller.dart';

void main() {
  group('WorkshopProductionExecutionAffinity', () {
    test('terminal execution from another project is stale', () {
      expect(
        WorkshopProductionExecutionAffinity.isStaleForProject(
          projectId: 'project:new',
          executionProjectId: 'project:old',
          executionStatus: WorkshopProductionExecutionStatus.failed,
          executionIsRunning: false,
        ),
        isTrue,
      );

      expect(
        WorkshopProductionExecutionAffinity.isStaleForProject(
          projectId: 'project:new',
          executionProjectId: 'project:new',
          executionStatus: WorkshopProductionExecutionStatus.failed,
          executionIsRunning: false,
        ),
        isFalse,
      );

      expect(
        WorkshopProductionExecutionAffinity.isStaleForProject(
          projectId: 'project:new',
          executionProjectId: 'project:old',
          executionStatus: WorkshopProductionExecutionStatus.running,
          executionIsRunning: true,
        ),
        isFalse,
      );

      expect(
        WorkshopProductionExecutionAffinity.isStaleForProject(
          projectId: 'project:new',
          executionProjectId: 'project:old',
          executionStatus: WorkshopProductionExecutionStatus.idle,
          executionIsRunning: false,
        ),
        isFalse,
      );
    });
  });

  group('WorkshopFinalBuildAttemptGate', () {
    test('a throwing build runs once until an explicit retry', () async {
      final gate = WorkshopFinalBuildAttemptGate();
      const projectId = 'project:failed';
      var calls = 0;
      Future<void> throwingBuild() async {
        calls++;
        throw StateError('workspace unavailable');
      }
      Future<void> autoAdvance() async {
        if (!gate.canAutoBuild(
          projectId: projectId,
          projectReadyForBuild: true,
          hasBuildResult: false,
        )) return;
        try {
          await throwingBuild();
        } catch (error) {
          gate.recordFailure(projectId, error.toString());
        }
      }
      for (var frame = 0; frame < 20; frame++) {
        await autoAdvance();
      }
      expect(calls, 1);
      expect(gate.failureFor(projectId), contains('workspace unavailable'));
      gate.clearFailure(projectId); // Explicit retry action.
      for (var frame = 0; frame < 20; frame++) {
        await autoAdvance();
      }
      expect(calls, 2);
    });

    test('late exception from an old project does not latch the newly selected one', () async {
      final gate = WorkshopFinalBuildAttemptGate();
      final build = Completer<void>();
      var activeProjectId = 'project:old';
      Future<void> startBuild() async {
        final capturedProjectId = activeProjectId;
        try {
          await build.future;
        } catch (error) {
          gate.recordFailure(capturedProjectId, error.toString());
        }
      }

      final pending = startBuild();
      activeProjectId = 'project:new';
      build.completeError(StateError('old project failed'));
      await pending;
      expect(gate.failureFor('project:old'), contains('old project failed'));
      expect(gate.failureFor(activeProjectId), isNull);
      expect(
        gate.canAutoBuild(
          projectId: activeProjectId,
          projectReadyForBuild: true,
          hasBuildResult: false,
        ),
        isTrue,
      );
    });

    test('normal automatic advance and other projects remain eligible', () {
      final gate = WorkshopFinalBuildAttemptGate();
      gate.recordFailure('old', 'build threw');
      bool canAutoBuild(String? projectId, {bool ready = true,
          bool hasResult = false}) => gate.canAutoBuild(
        projectId: projectId,
        projectReadyForBuild: ready,
        hasBuildResult: hasResult,
      );
      expect(canAutoBuild('old'), isFalse);
      expect(canAutoBuild('new'), isTrue);
      expect(canAutoBuild('new', ready: false), isFalse);
      expect(canAutoBuild('new', hasResult: true), isFalse);
      expect(canAutoBuild(null), isFalse);
      gate.clearFailure('old');
      expect(canAutoBuild('old'), isTrue);
    });
  });

  group('WorkshopFinalBuildRetryPolicy', () {
    test('retries only the final build after a failed artifact attempt', () {
      expect(
        WorkshopFinalBuildRetryPolicy.canRetry(
          projectReadyForBuild: true,
          hasBuildResult: true,
          hasVerifiedArtifact: false,
          isBusy: false,
        ),
        isTrue,
      );

      expect(
        WorkshopFinalBuildRetryPolicy.canRetry(
          projectReadyForBuild: true,
          hasBuildResult: true,
          hasVerifiedArtifact: true,
          isBusy: false,
        ),
        isFalse,
      );

      expect(
        WorkshopFinalBuildRetryPolicy.canRetry(
          projectReadyForBuild: false,
          hasBuildResult: true,
          hasVerifiedArtifact: false,
          isBusy: false,
        ),
        isFalse,
      );

      expect(
        WorkshopFinalBuildRetryPolicy.canRetry(
          projectReadyForBuild: true,
          hasBuildResult: false,
          hasVerifiedArtifact: false,
          isBusy: false,
        ),
        isFalse,
      );

      expect(
        WorkshopFinalBuildRetryPolicy.canRetry(
          projectReadyForBuild: true,
          hasBuildResult: true,
          hasVerifiedArtifact: false,
          isBusy: true,
        ),
        isFalse,
      );
    });
  });

  group('WorkshopProductionAutonomyPolicy', () {
    test('auto apply requires project approval and all validation boundaries', () {
      expect(
        WorkshopProductionAutonomyPolicy.canAutoApply(
          projectApproved: true,
          executionStatus: WorkshopProductionExecutionStatus.succeeded,
          inferenceReadyForApproval: true,
          sessionStatus: WorkspaceSessionStatus.validation,
        ),
        isTrue,
      );

      expect(
        WorkshopProductionAutonomyPolicy.canAutoApply(
          projectApproved: false,
          executionStatus: WorkshopProductionExecutionStatus.succeeded,
          inferenceReadyForApproval: true,
          sessionStatus: WorkspaceSessionStatus.validation,
        ),
        isFalse,
      );

      expect(
        WorkshopProductionAutonomyPolicy.canAutoApply(
          projectApproved: true,
          executionStatus: WorkshopProductionExecutionStatus.running,
          inferenceReadyForApproval: true,
          sessionStatus: WorkspaceSessionStatus.validation,
        ),
        isFalse,
      );

      expect(
        WorkshopProductionAutonomyPolicy.canAutoApply(
          projectApproved: true,
          executionStatus: WorkshopProductionExecutionStatus.succeeded,
          inferenceReadyForApproval: false,
          sessionStatus: WorkspaceSessionStatus.validation,
        ),
        isFalse,
      );

      expect(
        WorkshopProductionAutonomyPolicy.canAutoApply(
          projectApproved: true,
          executionStatus: WorkshopProductionExecutionStatus.succeeded,
          inferenceReadyForApproval: true,
          sessionStatus: WorkspaceSessionStatus.review,
        ),
        isFalse,
      );
    });
  });

  group('WorkshopProductionActionState', () {
    test('exposes run only after dashboard prepared a task', () {
      final none = WorkshopProductionActionState.resolve(
        hasPreparedTask: false,
        hasBoundHandle: false,
        inferenceReadyForApproval: false,
        sessionStatus: null,
        projectReadyForBuild: false,
        isBusy: false,
      );

      expect(none.action, WorkshopProductionUiAction.none);
      expect(none.enabled, isFalse);

      final run = WorkshopProductionActionState.resolve(
        hasPreparedTask: true,
        hasBoundHandle: false,
        inferenceReadyForApproval: false,
        sessionStatus: null,
        projectReadyForBuild: false,
        isBusy: false,
      );

      expect(run.action, WorkshopProductionUiAction.run);
      expect(run.enabled, isTrue);
    });

    test('never exposes owner review before successful validation', () {
      final state = WorkshopProductionActionState.resolve(
        hasPreparedTask: true,
        hasBoundHandle: true,
        inferenceReadyForApproval: false,
        sessionStatus: WorkspaceSessionStatus.validation,
        projectReadyForBuild: false,
        isBusy: false,
      );

      expect(state.action, WorkshopProductionUiAction.none);
      expect(state.enabled, isFalse);
    });

    test('successful validation exposes explicit review decision only', () {
      final state = WorkshopProductionActionState.resolve(
        hasPreparedTask: true,
        hasBoundHandle: true,
        inferenceReadyForApproval: true,
        sessionStatus: WorkspaceSessionStatus.validation,
        projectReadyForBuild: false,
        isBusy: false,
      );

      expect(state.action, WorkshopProductionUiAction.review);
      expect(state.enabled, isTrue);
      expect(state.label, contains('decidi'));
    });

    test('apply becomes available only for an approved session', () {
      final state = WorkshopProductionActionState.resolve(
        hasPreparedTask: true,
        hasBoundHandle: true,
        inferenceReadyForApproval: true,
        sessionStatus: WorkspaceSessionStatus.approved,
        projectReadyForBuild: false,
        isBusy: false,
      );

      expect(state.action, WorkshopProductionUiAction.apply);
      expect(state.enabled, isTrue);
      expect(state.label, contains('Applica'));
    });

    test('final build is exposed only after the project has no active task', () {
      final build = WorkshopProductionActionState.resolve(
        hasPreparedTask: false,
        hasBoundHandle: false,
        inferenceReadyForApproval: false,
        sessionStatus: null,
        projectReadyForBuild: true,
        isBusy: false,
      );

      expect(build.action, WorkshopProductionUiAction.build);
      expect(build.enabled, isTrue);
      expect(build.label, contains('APK'));

      final stillWorking = WorkshopProductionActionState.resolve(
        hasPreparedTask: true,
        hasBoundHandle: true,
        inferenceReadyForApproval: true,
        sessionStatus: WorkspaceSessionStatus.approved,
        projectReadyForBuild: true,
        isBusy: false,
      );

      expect(stillWorking.action, WorkshopProductionUiAction.apply);
      expect(stillWorking.enabled, isTrue);
    });

    test('blocked, completed and busy sessions expose no mutation action', () {
      for (final status in <WorkspaceSessionStatus>[
        WorkspaceSessionStatus.blocked,
        WorkspaceSessionStatus.completed,
        WorkspaceSessionStatus.cancelled,
      ]) {
        final state = WorkshopProductionActionState.resolve(
          hasPreparedTask: true,
          hasBoundHandle: true,
          inferenceReadyForApproval: true,
          sessionStatus: status,
          projectReadyForBuild: false,
          isBusy: false,
        );

        expect(state.action, WorkshopProductionUiAction.none);
        expect(state.enabled, isFalse);
      }

      final busy = WorkshopProductionActionState.resolve(
        hasPreparedTask: false,
        hasBoundHandle: false,
        inferenceReadyForApproval: false,
        sessionStatus: null,
        projectReadyForBuild: true,
        isBusy: true,
      );

      expect(busy.action, WorkshopProductionUiAction.none);
      expect(busy.enabled, isFalse);
    });
  });
}
