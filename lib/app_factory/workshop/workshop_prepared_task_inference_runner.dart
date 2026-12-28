import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_preflight_inference_pipeline.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_executor.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_resume_context.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_task_inference_pipeline.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';

/// Runs the existing multi-role Workshop inference pipeline for a task that
/// has already been prepared by [WorkshopProjectExecutor].
///
/// This is the project-lifecycle bridge between a task id and its authoritative
/// workspace session. It can forward a completed Cantiere preflight to the
/// Engineer, never creates a second workspace, never approves or applies
/// changes, and never reads Assistant configuration, models, memory or
/// conversation state.
final class WorkshopPreparedTaskInferenceRunner {
  const WorkshopPreparedTaskInferenceRunner({
    required WorkshopProjectExecutor executor,
    required WorkshopTaskInferencePipeline pipeline,
  })  : _executor = executor,
        _pipeline = pipeline;

  final WorkshopProjectExecutor _executor;
  final WorkshopTaskInferencePipeline _pipeline;

  Future<WorkshopTaskInferenceResult> run({
    required String taskId,
    WorkshopPreflightInferenceResult? preflight,
    WorkshopRejectedGateRetry? rejectedGateRetry,
    bool isOffline = false,
    CancellationToken? cancellationToken,
    void Function(WorkshopStage stage)? onStage,
  }) async {
    final session = _preparedSession(taskId);

    return _pipeline.run(
      session: session,
      preflight: preflight,
      rejectedGateRetry: rejectedGateRetry,
      isOffline: isOffline,
      cancellationToken: cancellationToken,
      onStage: onStage,
    );
  }

  /// Continues the exact prepared WorkspaceSession from an authoritative
  /// Cantiere semantic checkpoint. No second session or task state is created.
  Future<WorkshopTaskInferenceResult> runWithResumeContext({
    required String taskId,
    required WorkshopResumeContext resumeContext,
    WorkshopPreflightInferenceResult? preflight,
    WorkshopRejectedGateRetry? rejectedGateRetry,
    bool isOffline = false,
    CancellationToken? cancellationToken,
    void Function(WorkshopStage stage)? onStage,
  }) async {
    final session = _preparedSession(taskId);

    if (resumeContext.taskId.trim() != taskId.trim()) {
      throw StateError(
        'Workshop resume context belongs to task "${resumeContext.taskId}", '
        'not prepared task "${taskId.trim()}".',
      );
    }

    return _pipeline.runWithResumeContext(
      session: session,
      resumeContext: resumeContext,
      preflight: preflight,
      rejectedGateRetry: rejectedGateRetry,
      isOffline: isOffline,
      cancellationToken: cancellationToken,
      onStage: onStage,
    );
  }

  WorkspaceSession _preparedSession(String taskId) {
    final normalizedTaskId = taskId.trim();

    if (normalizedTaskId.isEmpty) {
      throw ArgumentError.value(
        taskId,
        'taskId',
        'Task id cannot be empty.',
      );
    }

    final session = _executor.sessionForTask(normalizedTaskId);

    if (session == null) {
      throw StateError(
        'No prepared WorkspaceSession exists for task "$normalizedTaskId".',
      );
    }

    return session;
  }
}
