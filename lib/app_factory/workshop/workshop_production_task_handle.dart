import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_apply_approval_gate.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_certified_library_evidence.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_prepared_task_lifecycle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_lifecycle_bundle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_plan.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_resume_context.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_reuse_library.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_task_inference_pipeline.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';

/// Stable UI-facing handle for one prepared Cantiere production task.
///
/// It keeps the authoritative project plan, task id and WorkspaceSession
/// together so the UI cannot accidentally approve or apply a different task
/// from the one prepared by the dashboard.
final class WorkshopProductionTaskHandle {
  const WorkshopProductionTaskHandle({
    required this.plan,
    required this.taskId,
    required this.session,
    this.rejectedGateRetry,
  });

  final WorkshopProjectPlan plan;
  final String taskId;
  final WorkspaceSession session;
  final WorkshopRejectedGateRetry? rejectedGateRetry;
}

/// Thin coordinator that turns the production bundle into explicit UI steps.
///
/// It owns no runtime, downloader, workspace, storage, model configuration or
/// memory. Inference, owner decision and real apply remain distinct calls.
final class WorkshopProductionTaskCoordinator {
  const WorkshopProductionTaskCoordinator({
    required WorkshopProductionLifecycleBundle bundle,
  }) : _bundle = bundle;

  final WorkshopProductionLifecycleBundle _bundle;

  /// Process-wide coalescing for the same final build while it is still in
  /// flight. Different UI/page/coordinator instances can observe the same
  /// authoritative project, so an instance-local busy flag is not sufficient
  /// to prevent duplicate remote dispatches.
  static final Map<String, Future<WorkshopBuildResult>> _inFlightFinalBuilds =
      <String, Future<WorkshopBuildResult>>{};

  /// Starts a project and prepares exactly its next task without running model
  /// inference and without mutating the real workspace.
  Future<WorkshopProductionTaskHandle> startAndPrepare({
    required String title,
    required String instruction,
    List<String> requirements = const <String>[],
    List<String> constraints = const <String>[],
    List<String> technologies = const <String>[],
    List<String> deliverables = const <String>[],
    List<String> validationCriteria = const <String>[],
    String? workspaceProjectId,
    bool buildRepair = false,
    bool isOffline = false,
  }) async {
    final plan = await _bundle.dashboardController.startPlannedProduction(
      title: title,
      instruction: instruction,
      requirements: requirements,
      constraints: constraints,
      technologies: technologies,
      deliverables: deliverables,
      validationCriteria: validationCriteria,
      workspaceProjectId: workspaceProjectId,
      buildRepair: buildRepair,
      isOffline: isOffline,
    );

    final session = await _bundle.dashboardController.prepareNextTask();
    final taskId = _bundle.dashboardController.state.activeTaskId?.trim();

    if (session == null || taskId == null || taskId.isEmpty) {
      throw StateError(
        'Workshop did not expose a prepared task after project preparation.',
      );
    }

    return WorkshopProductionTaskHandle(
      plan: plan,
      taskId: taskId,
      session: session,
    );
  }

  /// Recovers the stable handle for the task already prepared by the dashboard.
  ///
  /// This is the UI bridge used when the existing conversational page performs
  /// startProduction() and prepareNextTask() first. It only looks up the plan
  /// and WorkspaceSession already owned by the shared production bundle; it
  /// never creates a second session or mutates the real workspace.
  WorkshopProductionTaskHandle preparedHandle() {
    final state = _bundle.dashboardController.state;
    final requestId = state.requestId?.trim();
    final taskId = state.activeTaskId?.trim();

    if (requestId == null || requestId.isEmpty) {
      throw StateError(
        'Workshop has no active production request for a prepared task.',
      );
    }

    if (taskId == null || taskId.isEmpty) {
      throw StateError(
        'Workshop has no prepared task to expose to the production UI.',
      );
    }

    final plan = _bundle.dashboardController.engine.planOf(requestId);
    final session = _bundle.projectExecutor.sessionForTask(taskId);

    if (plan == null) {
      throw StateError(
        'Workshop has no project plan for active request "$requestId".',
      );
    }

    if (session == null) {
      throw StateError(
        'Workshop has no WorkspaceSession for prepared task "$taskId".',
      );
    }

    return WorkshopProductionTaskHandle(
      plan: plan,
      taskId: taskId,
      session: session,
    );
  }

  /// Runs the complete Cantiere model chain for the exact task represented by
  /// [handle]: Orchestrator -> Architect -> Engineer -> Reviewer review ->
  /// Reviewer validation. No approval or real apply happens here.
  ///
  /// Certified Module Library reuse is attempted first when the project has
  /// explicit owner approval. Only verified, conflict-free, addition-only
  /// package content can be staged into the authoritative VirtualWorkspace.
  ///
  /// If no certified remote reuse is selected, the historical verified local
  /// reuse snapshot remains the fallback. Existing project files are never
  /// overwritten by either automatic reuse path.
  ///
  /// A missing, offline, unverified or non-applicable Library/cache entry is a
  /// reuse miss: the normal AI path continues instead of blocking production.
  ///
  /// The production UI follows the configured Local / Cloud / Hybrid runtime
  /// by default. Offline execution remains available only when a caller
  /// explicitly requests it.
  Future<WorkshopTaskInferenceResult> runPrepared({
    required WorkshopProductionTaskHandle handle,
    bool isOffline = false,
    CancellationToken? cancellationToken,
  }) async {
    final retry = handle.rejectedGateRetry;
    if (retry != null) {
      final authoritativeSession =
          _bundle.projectExecutor.sessionForTask(handle.taskId);
      if (!identical(authoritativeSession, handle.session)) {
        throw StateError('Rejected Workshop retry no longer owns the prepared task.');
      }
      retry.requireRestoredSession(handle.session);
    }
    final remoteLibraryEvidence =
        await _stageCertifiedLibraryReuseIfAvailable(
          handle: handle,
          isOffline: isOffline,
        );
    final remoteLibraryReused = remoteLibraryEvidence != null;

    final preflight = await _bundle.preflight.run(
      request: handle.session.context.request,
      isOffline: isOffline,
      allowLocalReuse: !remoteLibraryReused,
      certifiedLibraryEvidence: remoteLibraryEvidence,
      cancellationToken: cancellationToken,
      onStage: _bundle.dashboardController.reportOperationalStage,
    );

    if (!remoteLibraryReused) {
      await _stageReusableSourceIfAvailable(
        handle: handle,
        assetId: preflight.reusedAsset?.id,
      );
    }

    return _bundle.taskLifecycle.runPrepared(
      taskId: handle.taskId,
      preflight: preflight,
      rejectedGateRetry: handle.rejectedGateRetry,
      isOffline: isOffline,
      cancellationToken: cancellationToken,
      onStage: _bundle.dashboardController.reportOperationalStage,
    );
  }

  /// Resumes the complete prepared-task model chain for the exact production
  /// handle from Cantiere-owned semantic state.
  ///
  /// The handle remains the authoritative plan/task/session bridge. The resume
  /// context is forwarded to the existing prepared-task lifecycle and does not
  /// create or own a second task, workspace, checkpoint, execution or provider
  /// state. A bounded preflight is still regenerated from the same request so
  /// Orchestrator/Architect guidance stays aligned with the prepared session.
  /// Reuse staging is idempotent for already-present workspace paths.
  Future<WorkshopTaskInferenceResult> runPreparedWithResumeContext({
    required WorkshopProductionTaskHandle handle,
    required WorkshopResumeContext resumeContext,
    bool isOffline = false,
    CancellationToken? cancellationToken,
  }) async {
    if (resumeContext.taskId.trim() != handle.taskId.trim()) {
      throw StateError(
        'Workshop resume context belongs to task "${resumeContext.taskId}", '
        'not production handle task "${handle.taskId}".',
      );
    }

    final authoritativeSession =
        _bundle.projectExecutor.sessionForTask(handle.taskId);
    if (!identical(authoritativeSession, handle.session)) {
      throw StateError(
        'Workshop production handle no longer references the authoritative '
        'WorkspaceSession for task "${handle.taskId}".',
      );
    }
    handle.rejectedGateRetry?.requireRestoredSession(handle.session);

    final remoteLibraryEvidence =
        await _stageCertifiedLibraryReuseIfAvailable(
          handle: handle,
          isOffline: isOffline,
        );
    final remoteLibraryReused = remoteLibraryEvidence != null;

    final preflight = await _bundle.preflight.run(
      request: handle.session.context.request,
      isOffline: isOffline,
      allowLocalReuse: !remoteLibraryReused,
      certifiedLibraryEvidence: remoteLibraryEvidence,
      cancellationToken: cancellationToken,
      onStage: _bundle.dashboardController.reportOperationalStage,
    );

    if (!remoteLibraryReused) {
      await _stageReusableSourceIfAvailable(
        handle: handle,
        assetId: preflight.reusedAsset?.id,
      );
    }

    return _bundle.taskLifecycle.runPreparedWithResumeContext(
      taskId: handle.taskId,
      resumeContext: resumeContext,
      preflight: preflight,
      rejectedGateRetry: handle.rejectedGateRetry,
      isOffline: isOffline,
      cancellationToken: cancellationToken,
      onStage: _bundle.dashboardController.reportOperationalStage,
    );
  }

  /// Records the owner's explicit decision for the exact prepared task.
  WorkspaceSession decide({
    required WorkshopProductionTaskHandle handle,
    required WorkshopApplyDecision decision,
    String rejectionReason = 'Workshop changes rejected by owner.',
  }) {
    return _bundle.taskLifecycle.decide(
      taskId: handle.taskId,
      decision: decision,
      rejectionReason: rejectionReason,
    );
  }

  /// Applies only an explicitly approved task and advances its authoritative
  /// project plan after the real workspace mutation succeeds.
  ///
  /// The active Dashboard task is verified before the mutating apply. Once
  /// apply + plan completion have succeeded through the existing guarded
  /// lifecycle, the Dashboard completes the same task again only at the project
  /// bookkeeping boundary. [WorkshopProjectExecutor.completeTask] is
  /// intentionally idempotent for a completed session, so this performs no
  /// second workspace write: it synchronizes WorkshopEngine stage/result and
  /// the observable Dashboard progress with the authoritative completed plan.
  Future<WorkspaceSession> applyApproved({
    required WorkshopProductionTaskHandle handle,
  }) async {
    final activeTaskId =
        _bundle.dashboardController.state.activeTaskId?.trim();

    if (activeTaskId != handle.taskId) {
      throw StateError(
        'Workshop dashboard active task changed before applying '
        '"${handle.taskId}".',
      );
    }

    final session = await _bundle.taskLifecycle.applyApprovedAndComplete(
      plan: handle.plan,
      taskId: handle.taskId,
    );

    _bundle.dashboardController.completeActiveTask();

    return session;
  }

  /// Runs the existing Build Lab against the exact real workspace bound to
  /// this production bundle, but only after the authoritative Cantiere project
  /// has completed and no prepared task remains active.
  ///
  /// After a successful artifact-producing build with no explicitly failed
  /// verification signal, a persisted-reuse bundle learns from the completed
  /// project: it records a verified project-template descriptor and attempts to
  /// capture a safe source snapshot. Learning is best-effort and never changes
  /// the build result.
  Future<WorkshopBuildResult> buildWorkspace({
    required WorkshopBuildTarget target,
    WorkshopBuildExecutionMode mode = WorkshopBuildExecutionMode.automatic,
    bool runTests = true,
    bool runAnalyzer = true,
    bool runFormatter = true,
    bool cleanBuild = false,
    List<String> arguments = const <String>[],
  }) async {
    final dashboardState = _bundle.dashboardController.state;
    final requestId = dashboardState.requestId?.trim();

    if (requestId == null || requestId.isEmpty) {
      throw StateError(
        'Workshop final build requires an active production project.',
      );
    }

    final plan = _bundle.dashboardController.engine.planOf(requestId);

    if (plan == null) {
      throw StateError(
        'Workshop has no authoritative project plan for "$requestId".',
      );
    }

    final isolatedWorkspacePath =
        _bundle.projectExecutor
            .workspacePathForProject(plan.effectiveWorkspaceProjectId)
            ?.trim();
    final workspaceRootPath =
        isolatedWorkspacePath != null && isolatedWorkspacePath.isNotEmpty
            ? isolatedWorkspacePath
            : _bundle.workspaceRootPath?.trim();

    if (workspaceRootPath == null || workspaceRootPath.isEmpty) {
      throw StateError(
        'Workshop production bundle has no authoritative workspace path.',
      );
    }

    final activeTaskId = dashboardState.activeTaskId?.trim();
    final allTasksCompleted = plan.tasks.every((task) => task.completed);

    if (!plan.isComplete ||
        !allTasksCompleted ||
        (activeTaskId != null && activeTaskId.isNotEmpty)) {
      throw StateError(
        'Workshop final build is allowed only after every project task has '
        'completed and no active task remains.',
      );
    }

    final buildKey = _finalBuildKey(
      plan: plan,
      workspaceRootPath: workspaceRootPath,
      target: target,
      mode: mode,
      runTests: runTests,
      runAnalyzer: runAnalyzer,
      runFormatter: runFormatter,
      cleanBuild: cleanBuild,
      arguments: arguments,
    );

    final alreadyRunning = _inFlightFinalBuilds[buildKey];
    if (alreadyRunning != null) {
      return alreadyRunning;
    }

    final buildFuture = _runFinalBuildOnce(
      plan: plan,
      workspaceRootPath: workspaceRootPath,
      target: target,
      mode: mode,
      runTests: runTests,
      runAnalyzer: runAnalyzer,
      runFormatter: runFormatter,
      cleanBuild: cleanBuild,
      arguments: arguments,
    );
    _inFlightFinalBuilds[buildKey] = buildFuture;

    try {
      return await buildFuture;
    } finally {
      if (identical(_inFlightFinalBuilds[buildKey], buildFuture)) {
        _inFlightFinalBuilds.remove(buildKey);
      }
    }
  }

  Future<WorkshopBuildResult> _runFinalBuildOnce({
    required WorkshopProjectPlan plan,
    required String workspaceRootPath,
    required WorkshopBuildTarget target,
    required WorkshopBuildExecutionMode mode,
    required bool runTests,
    required bool runAnalyzer,
    required bool runFormatter,
    required bool cleanBuild,
    required List<String> arguments,
  }) async {
    final result = await _bundle.dashboardController.buildProject(
      projectPath: workspaceRootPath,
      target: target,
      mode: mode,
      runTests: runTests,
      runAnalyzer: runAnalyzer,
      runFormatter: runFormatter,
      cleanBuild: cleanBuild,
      arguments: arguments,
    );

    if (_isReusableBuild(result)) {
      try {
        await _learnFromSuccessfulBuild(
          plan: plan,
          target: target,
          result: result,
          workspaceRootPath: workspaceRootPath,
        );
      } catch (_) {
        // Learning is an optimization. A successful build must never become a
        // failed build because reusable-cache persistence/capture is stale.
      }
    }

    return result;
  }

  static String _finalBuildKey({
    required WorkshopProjectPlan plan,
    required String workspaceRootPath,
    required WorkshopBuildTarget target,
    required WorkshopBuildExecutionMode mode,
    required bool runTests,
    required bool runAnalyzer,
    required bool runFormatter,
    required bool cleanBuild,
    required List<String> arguments,
  }) {
    return <Object>[
      plan.effectiveWorkspaceProjectId,
      workspaceRootPath,
      target.name,
      mode.name,
      runTests,
      runAnalyzer,
      runFormatter,
      cleanBuild,
      arguments.join('\u001f'),
    ].join('\u001e');
  }

  Future<WorkshopCertifiedLibraryEvidencePack?> _stageCertifiedLibraryReuseIfAvailable({
    required WorkshopProductionTaskHandle handle,
    required bool isOffline,
  }) async {
    if (isOffline) {
      return null;
    }

    final service = _bundle.libraryReuseService;
    final approval = _bundle.dashboardController.state.projectApproval;

    if (service == null ||
        approval == null ||
        approval.projectId.trim() != handle.plan.id.trim()) {
      return null;
    }

    final result = await service.stageForPreparedTask(
      plan: handle.plan,
      session: handle.session,
      approval: approval,
    );

    return result.reused ? result.evidence : null;
  }

  Future<void> _stageReusableSourceIfAvailable({
    required WorkshopProductionTaskHandle handle,
    required String? assetId,
  }) async {
    final normalizedAssetId = assetId?.trim();
    if (normalizedAssetId == null || normalizedAssetId.isEmpty) {
      return;
    }

    final snapshot =
        _bundle.reuseSourceSnapshots?.forAsset(normalizedAssetId);
    if (snapshot == null) {
      return;
    }

    try {
      await _bundle.reuseSourceSnapshotService.stageInto(
        snapshot: snapshot,
        session: handle.session,
      );
    } catch (_) {
      // Reuse is an optimization, never a new availability dependency.
      // A stale/missing local snapshot falls back to the historical AI path.
    }
  }

  bool _isReusableBuild(WorkshopBuildResult result) {
    if (!result.succeeded || !result.hasArtifact || result.errors.isNotEmpty) {
      return false;
    }
    if (result.testsPassed == false ||
        result.analysisPassed == false ||
        result.formatPassed == false) {
      return false;
    }
    return true;
  }

  Future<void> _learnFromSuccessfulBuild({
    required WorkshopProjectPlan plan,
    required WorkshopBuildTarget target,
    required WorkshopBuildResult result,
    required String workspaceRootPath,
  }) async {
    final library = _bundle.reuseLibrary;
    if (library == null) return;

    var validationScore = 0.8;
    if (result.testsPassed == true) validationScore += 0.07;
    if (result.analysisPassed == true) validationScore += 0.07;
    if (result.formatPassed == true) validationScore += 0.03;
    validationScore = validationScore.clamp(0.0, 0.97).toDouble();

    final assetId = 'build:${plan.id}:${target.name}';
    final snapshotIndex = _bundle.reuseSourceSnapshots;
    final snapshotsRootPath = _bundle.reuseSnapshotsRootPath?.trim();

    List<String> entryPaths = const <String>[];
    if (snapshotIndex != null &&
        snapshotsRootPath != null &&
        snapshotsRootPath.isNotEmpty) {
      try {
        final snapshot = await _bundle.reuseSourceSnapshotService.capture(
          assetId: assetId,
          workspaceRootPath: workspaceRootPath,
          snapshotsRootPath: snapshotsRootPath,
        );
        snapshotIndex.register(snapshot);
        entryPaths = snapshot.files.take(32).toList(growable: false);
        final persistSnapshots = _bundle.onReuseSourceSnapshotsChanged;
        if (persistSnapshots != null) {
          await persistSnapshots(snapshotIndex);
        }
      } catch (_) {
        // Metadata reuse remains valuable even when a source snapshot cannot be
        // captured (e.g. no allow-listed source or transient storage failure).
      }
    }

    final descriptionParts = <String>[
      plan.goal.trim(),
      ...plan.requirements.map((value) => value.trim()),
      ...plan.deliverables.map((value) => value.trim()),
    ].where((value) => value.isNotEmpty).toList(growable: false);

    final asset = _bundle.reuseCaptureService.captureVerifiedOutput(
      id: assetId,
      name: plan.title,
      description: descriptionParts.isEmpty
          ? 'Verified ${target.name} Workshop project.'
          : descriptionParts.join(' | '),
      validationScore: validationScore,
      origin: WorkshopReusableAssetOrigin.completedProject,
      kind: WorkshopReusableAssetKind.projectTemplate,
      target: target.name,
      artifactPath: result.artifactPath,
      sourceProjectId: plan.id,
      tags: <String>[...plan.technologies, target.name],
      capabilities: <String>[
        ...plan.requirements,
        ...plan.deliverables,
      ],
      entryPaths: entryPaths,
      createdAt: result.finishedAt,
    );

    if (asset == null) return;

    library.register(asset);
    final persistLibrary = _bundle.onReuseLibraryChanged;
    if (persistLibrary != null) {
      await persistLibrary(library);
    }
  }
}
