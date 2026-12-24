import 'dart:async';

import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emission_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emission_store.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emissions_page.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_assignments.dart';
import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_apply_approval_gate.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_artifact_digest.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_repair.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_conversation_selection.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_dashboard_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_device_acceptance.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_gate_evidence_export.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_execution_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_recovery_coordinator.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_lifecycle_bundle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_task_handle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_plan.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_task_inference_pipeline.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/native/platform/android_intent_handler.dart';

/// Production shell for the guarded Cantiere pipeline.
///
/// Long-running inference is owned by [executionController], outside this
/// widget. Rebuilding or detaching the page therefore cannot start duplicate
/// work. Reviewer validation and explicit owner approval remain the only path
/// to workspace mutation.
final class WorkshopProductionDashboardPage extends StatefulWidget {
  const WorkshopProductionDashboardPage({
    super.key,
    required this.bundle,
    required this.modelAssignments,
    required this.executionController,
    required this.chatController,
    this.recoveryCoordinator,
    this.startNewDraftScope,
    this.emissionStore,
    this.localOnly = false,
    this.openEmittedApp,
    this.revealEmittedApp,
    AndroidIntentHandler? androidIntentHandler,
  }) : _androidIntentHandler = androidIntentHandler;

  final WorkshopProductionLifecycleBundle bundle;
  final List<WorkshopModelAssignment> modelAssignments;
  final WorkshopProductionExecutionController executionController;
  final WorkshopChatController chatController;
  final WorkshopProductionRecoveryCoordinator? recoveryCoordinator;
  final VoidCallback? startNewDraftScope;
  final WorkshopAppEmissionStore? emissionStore;
  final bool localOnly;
  final WorkshopEmissionAction? openEmittedApp;
  final WorkshopEmissionAction? revealEmittedApp;
  final AndroidIntentHandler? _androidIntentHandler;

  @override
  State<WorkshopProductionDashboardPage> createState() =>
      _WorkshopProductionDashboardPageState();
}

class _WorkshopProductionDashboardPageState
    extends State<WorkshopProductionDashboardPage> {
  late final WorkshopProductionTaskCoordinator _coordinator;
  late final WorkshopBuildRepairPreparer _repairPreparer;
  late final AndroidIntentHandler _androidIntentHandler;
  late final WorkshopAppEmissionController _emissions;
  WorkshopBuildResult? _buildResult;
  final _finalBuildAttemptGate = WorkshopFinalBuildAttemptGate();
  WorkshopDeviceAcceptanceReceipt? _acceptanceReceipt;
  bool _installAttempted = false;
  bool _installerOpened = false;
  bool? _apkInstallationVerificationPassed;
  bool _mutationBusy = false;
  bool _autoAdvanceScheduled = false;
  String? _error;
  WorkshopGateEvidenceCopyFeedback? _gateEvidenceCopyStatus;

  @override
  void initState() {
    super.initState();
    _emissions = WorkshopAppEmissionController(registry: widget.emissionStore?.load());
    _coordinator = WorkshopProductionTaskCoordinator(bundle: widget.bundle);
    _repairPreparer = WorkshopBuildRepairPreparer(bundle: widget.bundle);
    _androidIntentHandler =
        widget._androidIntentHandler ?? AndroidIntentHandler();
    _buildResult = widget.bundle.dashboardController.state.lastBuildResult;
    widget.bundle.dashboardController.addListener(_onLifecycleChanged);
    widget.executionController.addListener(_onLifecycleChanged);
    unawaited(_restoreDeviceAcceptance());
    WidgetsBinding.instance.addPostFrameCallback((_) => _scheduleAutoAdvance());
  }

  @override
  void dispose() {
    widget.bundle.dashboardController.removeListener(_onLifecycleChanged);
    widget.executionController.removeListener(_onLifecycleChanged);
    super.dispose();
  }

  void _onLifecycleChanged() {
    if (!mounted) return;
    setState(() {
      _buildResult = widget.bundle.dashboardController.state.lastBuildResult;
      if (_gateEvidenceCopyStatus != null &&
          !_gateEvidenceCopyStatus!.isFor(
            projectId: widget.bundle.dashboardController.state.projectId,
            taskId: _activeTaskId,
          )) {
        _gateEvidenceCopyStatus = null;
      }
    });
    _scheduleAutoAdvance();
  }

  void _scheduleAutoAdvance() {
    if (!mounted || _autoAdvanceScheduled) return;
    _autoAdvanceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _autoAdvanceScheduled = false;
      if (mounted) await _autoAdvance();
    });
  }

  Future<void> _autoAdvance() async {
    final dashboard = widget.bundle.dashboardController.state;
    var execution = widget.executionController.state;
    if (_mutationBusy || execution.isRunning || dashboard.isBusy) return;
    final taskId = _activeTaskId;

    if (taskId != null && taskId.isNotEmpty) {
      if (WorkshopProductionExecutionAffinity.isStaleForProject(
        projectId: dashboard.projectId,
        executionProjectId: execution.handle?.plan.id,
        executionStatus: execution.status,
        executionIsRunning: execution.isRunning,
      )) {
        await widget.executionController.abandonCurrentExecution();
        if (widget.executionController.state.status !=
            WorkshopProductionExecutionStatus.idle) {
          widget.executionController.reset();
        }
        execution = widget.executionController.state;
      }

      if (execution.status == WorkshopProductionExecutionStatus.idle) {
        await _runPreparedTask();
      } else if (WorkshopProductionAutonomyPolicy.canAutoApply(
        projectApproved: _projectApprovalAuthorizesCurrentProject,
        executionStatus: execution.status,
        inferenceReadyForApproval:
            _currentInferenceResult?.readyForApproval == true,
        sessionStatus: _currentHandle?.session.status,
      )) {
        await _approveAndApplyValidatedTask();
      }
      return;
    }

    if (_finalBuildAttemptGate.canAutoBuild(
      projectId: _activePlan?.id,
      projectReadyForBuild: _projectReadyForBuild,
      hasBuildResult: _buildResult != null,
    )) {
      await _buildCompletedProject();
    }
  }

  Future<void> _runPreparedTask({bool retry = false}) async {
    if (_mutationBusy || widget.executionController.state.isRunning) return;
    final taskId = _activeTaskId;
    if (taskId == null || taskId.isEmpty) return;

    setState(() {
      _error = null;
      _gateEvidenceCopyStatus = null;
    });
    try {
      final result = retry
          ? await widget.executionController.retry(forceOffline: widget.localOnly)
          : await widget.executionController.start(
              isOffline: widget.localOnly || widget.executionController.state.isOffline,
            );
      if (!mounted) return;
      if (!result.readyForApproval) {
        final rawSummary = result.review.approved
            ? result.validation?.summary.trim()
            : result.review.summary.trim();
        final summary = rawSummary == null || rawSummary.isEmpty
            ? null
            : rawSummary.length <= 240
            ? rawSummary
            : '${rawSummary.substring(0, 240)}…';
        setState(() {
          _error = summary == null
              ? 'Il task è stato elaborato ma non ha superato la revisione.'
              : 'Il task non ha superato i gate: $summary';
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Esecuzione del task non riuscita: $error');
    }
  }

  bool get _projectApprovalAuthorizesCurrentProject {
    final state = widget.bundle.dashboardController.state;
    return state.isProjectApproved;
  }

  /// Continues an already owner-authorized project without asking a
  /// non-programmer to approve every generated file. This path is reachable
  /// only after Engineer output has passed Reviewer + validation and therefore
  /// preserves all existing workspace safety gates.
  Future<void> _approveAndApplyValidatedTask() async {
    final handle = _currentHandle;
    final result = _currentInferenceResult;
    if (_mutationBusy ||
        handle == null ||
        result == null ||
        !result.readyForApproval ||
        !_projectApprovalAuthorizesCurrentProject ||
        handle.session.status != WorkspaceSessionStatus.validation) {
      return;
    }

    try {
      _coordinator.decide(
        handle: handle,
        decision: WorkshopApplyDecision.approve,
      );
      await _applyApprovedTask();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Continuazione autonoma del task non riuscita: $error';
        });
      }
    }
  }

  Future<void> _reviewChanges() async {
    final handle = _currentHandle;
    final result = _currentInferenceResult;
    if (handle == null || result == null || !result.readyForApproval) return;

    final decision = await showDialog<WorkshopApplyDecision>(
      context: context,
      builder: (dialogContext) {
        final files = handle.session.diff.files;
        final validation = result.validation;
        return AlertDialog(
          title: const Text('Revisione modifiche Cantiere'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('Reviewer: ${result.review.summary}'),
                  const SizedBox(height: 8),
                  Text(
                    'Validazione: ${validation?.summary ?? 'non disponibile'}',
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'File modificati (${files.length})',
                    style: Theme.of(dialogContext).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  if (files.isEmpty)
                    const Text('Nessuna modifica staged.')
                  else
                    ...files.map(
                      (file) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('${file.changeType.name}: ${file.path}'),
                      ),
                    ),
                  if (result.review.findings.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      'Osservazioni Reviewer',
                      style: Theme.of(dialogContext).textTheme.titleSmall,
                    ),
                    ...result.review.findings.map(Text.new),
                  ],
                  if (result.review.warnings.isNotEmpty ||
                      (validation?.warnings.isNotEmpty ?? false)) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      'Avvisi',
                      style: Theme.of(dialogContext).textTheme.titleSmall,
                    ),
                    ...result.review.warnings.map(Text.new),
                    ...?validation?.warnings.map(Text.new),
                  ],
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Chiudi'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(WorkshopApplyDecision.reject),
              child: const Text('Rifiuta'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop(WorkshopApplyDecision.approve),
              child: const Text('Approva e continua'),
            ),
          ],
        );
      },
    );

    if (decision == null || !mounted) return;
    try {
      _coordinator.decide(handle: handle, decision: decision);
      if (decision == WorkshopApplyDecision.reject) {
        setState(() => _error = 'Modifiche rifiutate dal proprietario.');
        return;
      }
      await _applyApprovedTask();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = 'Decisione sulle modifiche non riuscita: $error',
        );
      }
    }
  }

  Future<void> _applyApprovedTask() async {
    final handle = _currentHandle;
    if (_mutationBusy ||
        handle == null ||
        handle.session.status != WorkspaceSessionStatus.approved ||
        !handle.session.isApplyApproved) {
      return;
    }

    setState(() {
      _mutationBusy = true;
      _error = null;
    });
    try {
      await _coordinator.applyApproved(handle: handle);
      await widget.executionController.markCurrentExecutionCompleted();
      if (!mounted) return;
      widget.executionController.resetForNextTask();

      if (!_projectReadyForBuild) {
        final session = await widget.bundle.dashboardController
            .prepareNextTask();
        if (!mounted) return;
        if (session == null && !_projectReadyForBuild) {
          setState(() {
            _error = 'Il progetto non è completo e non esiste un altro task eseguibile.';
          });
        }
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = 'Applicazione delle modifiche non riuscita: $error',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
        _scheduleAutoAdvance();
      }
    }
  }

  Future<bool> _closeProjectForNewConversation() async {
    if (_mutationBusy) {
      return false;
    }

    setState(() {
      _mutationBusy = true;
      _error = null;
    });

    try {
      await widget.executionController.parkCurrentExecution();

      final dashboardController = widget.bundle.dashboardController;
      final recovery = widget.recoveryCoordinator;
      if (recovery != null && dashboardController.state.hasProject) {
        // "Nuova conversazione" parks the project; it does not destroy it.
        await recovery.saveCurrent(dashboardController);
      }

      // A new conversation must not inherit execution mode or terminal UI
      // state from the parked project. Its durable execution remains in the
      // store and will restore its own mode if explicitly reopened later.
      widget.executionController.reset();

      dashboardController.forgetProduction();
      widget.executionController.clearBuildRepairChain();

      if (!mounted) {
        return true;
      }

      setState(() {
        _buildResult = null;
        _acceptanceReceipt = null;
        _installAttempted = false;
        _installerOpened = false;
        _apkInstallationVerificationPassed = null;
        _error = null;
      });

      return true;
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Parcheggio del progetto non riuscito: $error';
        });
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
      }
    }
  }

  Future<void> _deleteSavedProject(WorkshopSavedProjectSummary project) async {
    final recovery = widget.recoveryCoordinator;
    if (recovery == null || _mutationBusy) {
      return;
    }

    setState(() {
      _mutationBusy = true;
      _error = null;
    });

    try {
      final dashboardController = widget.bundle.dashboardController;
      final activeProjectId = dashboardController.state.projectId?.trim();
      if (activeProjectId == project.projectId) {
        await widget.executionController.cancelAndWait();
        await widget.executionController.abandonCurrentExecution();
        if (widget.executionController.state.status !=
            WorkshopProductionExecutionStatus.idle) {
          widget.executionController.reset();
        }
        dashboardController.forgetProduction();
        widget.executionController.clearBuildRepairChain();
      }

      await recovery.removeProject(project.projectId);
      if (!mounted) {
        return;
      }
      setState(() {
        _buildResult = null;
        _error = null;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Progetto “${project.title}” eliminato.')),
        );
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Eliminazione del progetto non riuscita: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
      }
    }
  }

  Future<void> _openSavedProjects() async {
    final recovery = widget.recoveryCoordinator;
    if (recovery == null || _mutationBusy) {
      return;
    }

    final projects = await recovery.listSavedProjects();
    if (!mounted) {
      return;
    }

    if (projects.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Non ci sono progetti salvati.')),
        );
      return;
    }

    final selectedProjectId = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        return SafeArea(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            itemCount: projects.length + 1,
            separatorBuilder: (_, index) =>
                index == 0 ? const Divider() : const SizedBox(height: 4),
            itemBuilder: (context, index) {
              if (index == 0) {
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Progetti',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  subtitle: const Text(
                    'Scegli un progetto salvato da riprendere nel Cantiere.',
                  ),
                );
              }

              final project = projects[index - 1];
              final percent = (project.progress * 100).round();
              final updated = project.updatedAt.toLocal();
              final updatedLabel =
                  '${updated.day.toString().padLeft(2, '0')}/'
                  '${updated.month.toString().padLeft(2, '0')}/'
                  '${updated.year} '
                  '${updated.hour.toString().padLeft(2, '0')}:'
                  '${updated.minute.toString().padLeft(2, '0')}';

              return Card(
                child: ListTile(
                  leading: const Icon(Icons.folder_open_outlined),
                  title: Text(
                    project.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${project.status.name} · $percent% · $updatedLabel',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      IconButton(
                        tooltip: 'Elimina progetto',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () =>
                            Navigator.of(sheetContext)
                                .pop('delete:${project.projectId}'),
                      ),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                  onTap: () =>
                      Navigator.of(sheetContext).pop(project.projectId),
                ),
              );
            },
          ),
        );
      },
    );

    if (selectedProjectId == null || !mounted) {
      return;
    }

    const deletePrefix = 'delete:';
    if (selectedProjectId.startsWith(deletePrefix)) {
      final projectId = selectedProjectId.substring(deletePrefix.length);
      WorkshopSavedProjectSummary? selectedProject;
      for (final candidate in projects) {
        if (candidate.projectId == projectId) {
          selectedProject = candidate;
          break;
        }
      }
      if (selectedProject == null) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Elimina progetto'),
          content: Text(
            'Eliminare definitivamente “${selectedProject!.title}”? '
            'Il progetto salvato non potrà essere ripreso.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Annulla'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Elimina'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        await _deleteSavedProject(selectedProject);
      }
      return;
    }

    final dashboardController = widget.bundle.dashboardController;
    final currentProjectId = dashboardController.state.projectId?.trim();
    if (currentProjectId == selectedProjectId) {
      return;
    }

    if (dashboardController.state.hasProject) {
      final parked = await _closeProjectForNewConversation();
      if (!parked || !mounted) {
        return;
      }
    }

    setState(() {
      _mutationBusy = true;
      _error = null;
    });

    try {
      var restored = false;
      try {
        restored = await recovery.restoreProject(
          dashboardController,
          projectId: selectedProjectId,
        );
      } on WorkshopLegacyModelBindingRequired catch (binding) {
        if (!mounted) return;
        final models = binding.currentAssignments
            .map(
              (assignment) =>
                  '${assignment.role.id}: ${assignment.modelId}',
            )
            .join('\n');
        final bindCurrent = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Conferma modelli del progetto'),
            content: Text(
              'Questo progetto è stato salvato prima del binding dei modelli. '
              'Per evitare cambi di modello silenziosi, conferma una sola volta '
              'la configurazione corrente:\n\n$models',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Annulla'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Usa questi modelli'),
              ),
            ],
          ),
        );
        if (bindCurrent != true || !mounted) {
          return;
        }
        restored = await recovery.restoreProject(
          dashboardController,
          projectId: selectedProjectId,
          bindLegacyAssignments: true,
        );
      }

      if (!restored) {
        throw StateError('Il progetto selezionato non è più disponibile.');
      }

      final recoveredTaskId = dashboardController.state.activeTaskId?.trim();
      if (recoveredTaskId != null && recoveredTaskId.isNotEmpty) {
        await widget.executionController
            .restorePersistentExecutionForPreparedTask();
      }

      widget.chatController
        ..clearConversation()
        ..addSystemMessage(
          'Progetto “${dashboardController.state.projectTitle ?? selectedProjectId}” '
          'recuperato dal menu Progetti.',
        );

      if (!mounted) {
        return;
      }

      setState(() {
        _buildResult = dashboardController.state.lastBuildResult;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Recupero del progetto non riuscito: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
        _scheduleAutoAdvance();
      }
    }
  }

  Future<void> _retryFinalBuildOnly() async {
    if (!WorkshopFinalBuildRetryPolicy.canRetry(
      projectReadyForBuild: _projectReadyForBuild,
      hasBuildResult: _buildResult != null || _hasFinalBuildException,
      hasVerifiedArtifact: _hasVerifiedArtifact,
      isBusy: _mutationBusy,
    )) {
      return;
    }

    final projectId = _activePlan?.id;
    if (projectId == null) return;
    // Only the explicit owner action re-arms a failed attempt.
    _finalBuildAttemptGate.clearFailure(projectId);
    setState(() {
      _buildResult = null;
      _error = null;
    });

    await _buildCompletedProject();
  }

  Future<void> _buildCompletedProject() async {
    if (_mutationBusy || !_projectReadyForBuild || _buildResult != null) return;
    final emissionStore = widget.emissionStore;
    final failedPlan = _activePlan;
    if (failedPlan == null ||
        _finalBuildAttemptGate.failureFor(failedPlan.id) != null) return;

    setState(() {
      _mutationBusy = true;
      _error = null;
    });
    try {
      final isOffline = widget.localOnly || widget.executionController.state.isOffline;
      final result = await _coordinator.buildWorkspace(
        target: workshopBuildTargetForPlatform(defaultTargetPlatform, isWeb: kIsWeb),
        mode: isOffline
            ? WorkshopBuildExecutionMode.offlineLocal
            : WorkshopBuildExecutionMode.automatic,
      );
      final emission = await emissionStore?.recordVerifiedBuild(
        result: result,
        projectId: failedPlan.effectiveWorkspaceProjectId,
        appName: failedPlan.title,
      );
      if (emission != null) _emissions.register(emission);
      if (!mounted) return;

      final planner = _repairPreparer.planner;
      final assessment = planner.assess(result);
      if (assessment.isVerifiedSuccess) {
        _finalBuildAttemptGate.clearFailure(failedPlan.id);
        widget.executionController.clearBuildRepairChain();
        setState(() {
          _buildResult = result;
          _error = null;
        });
        return;
      }

      if (assessment.isRepairable) {
        final rootProjectId =
            widget.executionController.buildRepairRootProjectId ??
            failedPlan.id;
        final reservation = widget.executionController
            .reserveBuildRepairAttempt(
              rootProjectId: rootProjectId,
              failureSignature: planner.failureSignature(result),
            );

        if (reservation == WorkshopBuildRepairReservation.repeatedFailure) {
          setState(() {
            _buildResult = result;
            _error =
                'Build non riuscita: il repair ha prodotto lo stesso guasto '
                'del tentativo precedente. Catena interrotta per evitare un loop.';
          });
          return;
        }

        if (reservation == WorkshopBuildRepairReservation.budgetExhausted) {
          setState(() {
            _buildResult = result;
            _error =
                'Build non riuscita e limite di riparazione automatica raggiunto '
                '(${widget.executionController.policy.maxBuildRepairAttempts}).';
          });
          return;
        }

        final repairNumber = widget.executionController.buildRepairAttempts;
        final sourceApproval =
            widget.bundle.dashboardController.state.projectApproval;
        final inheritsProjectAuthorization =
            sourceApproval != null && sourceApproval.projectId == failedPlan.id;

        await _repairPreparer.prepare(
          failedPlan: failedPlan,
          failedBuild: result,
          repairNumber: repairNumber,
          isOffline: isOffline,
        );
        if (!mounted) return;

        // A bounded repair is a continuation of the product the owner already
        // authorized, not a new product request. Preserve that authorization
        // only when the failed project itself carried valid project-scoped
        // approval. The repair project still receives a distinct approval id
        // and must pass Engineer -> Reviewer -> validation -> guarded apply.
        if (inheritsProjectAuthorization) {
          widget.bundle.dashboardController.approveCurrentProject(
            approvedBy: sourceApproval.approvedBy,
            derivedFromApprovalId: sourceApproval.approvalId,
          );
        }

        widget.executionController.resetForNextTask();
        setState(() {
          _buildResult = null;
          _error = null;
        });
        _scheduleAutoAdvance();
        return;
      }

      widget.executionController.clearBuildRepairChain();
      setState(() {
        _buildResult = result;
        _error = assessment.disposition == WorkshopBuildDisposition.cancelled
            ? 'Build finale annullata.'
            : 'Build finale non riparabile automaticamente: '
                  '${assessment.reason ?? result.message ?? result.status.name}';
      });
    } catch (error) {
      if (mounted) {
        final message = 'Build finale del progetto non riuscita: $error';
        // Unlike a normal failed build result, an exception can leave
        // lastBuildResult null. Latch it before the finally block schedules
        // another frame, including an exception while preparing a repair.
        // Record only the identity captured before the asynchronous build.
        // Another active project (including a newly prepared repair plan)
        // has its own lifecycle and must never inherit this exception latch.
        _finalBuildAttemptGate.recordFailure(failedPlan.id, message);
        if (_activePlan?.id == failedPlan.id) {
          setState(() => _error = message);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
        _scheduleAutoAdvance();
      }
    }
  }

  Future<void> _shareVerifiedArtifact() async {
    final artifactPath = _buildResult?.artifactPath?.trim();
    if (!_hasVerifiedArtifact ||
        artifactPath == null ||
        artifactPath.isEmpty ||
        _mutationBusy) {
      return;
    }

    setState(() {
      _mutationBusy = true;
      _error = null;
    });

    try {
      final title = widget.bundle.dashboardController.state.projectTitle
          ?.trim();
      final shared = await _androidIntentHandler.shareApk(
        artifactPath,
        displayName: title == null || title.isEmpty ? 'cantiere-app' : title,
      );
      final shareError = shared.fold<String?>(
        (failure) => failure.toString(),
        (didOpen) => didOpen
            ? null
            : 'Android non ha aperto il pannello di condivisione.',
      );
      if (shareError != null && mounted) {
        setState(() => _error = shareError);
      }
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
      }
    }
  }

  Future<void> _installVerifiedArtifact() async {
    final artifactPath = _buildResult?.artifactPath?.trim();
    if (!_hasVerifiedArtifact ||
        artifactPath == null ||
        artifactPath.isEmpty ||
        _mutationBusy) {
      return;
    }

    setState(() {
      _mutationBusy = true;
      _installAttempted = true;
      _installerOpened = false;
      _apkInstallationVerificationPassed = null;
      _error = null;
    });

    try {
      final verification = await _androidIntentHandler.verifyApk(artifactPath);
      final verificationError = verification.fold<String?>(
        (failure) => failure.toString(),
        (details) {
          if (details['valid'] == true) {
            return null;
          }
          final reason = details['reason']?.toString().trim();
          return reason == null || reason.isEmpty
              ? 'APK generato non valido.'
              : 'APK generato non valido: $reason';
        },
      );

      if (verificationError != null) {
        if (mounted) {
          setState(() {
            _apkInstallationVerificationPassed = false;
            _error = verificationError;
          });
        }
        await _persistDeviceAcceptance(generatedAppOpened: null);
        return;
      }

      if (mounted) {
        setState(() => _apkInstallationVerificationPassed = true);
      }

      final opened = await _androidIntentHandler.openApkInstaller(artifactPath);
      final didOpen = opened.fold<bool>((_) => false, (value) => value);
      final installError = opened.fold<String?>(
        (failure) => failure.toString(),
        (value) => value
            ? null
            : 'Android non ha aperto il programma di installazione.',
      );

      if (mounted) {
        setState(() {
          _installerOpened = didOpen;
          if (installError != null) {
            _error = installError;
          }
        });
      }
      await _persistDeviceAcceptance(generatedAppOpened: null);
    } finally {
      if (mounted) {
        setState(() => _mutationBusy = false);
      }
    }
  }

  Future<void> _restoreDeviceAcceptance() async {
    final store = await WorkshopDeviceAcceptanceStore.open();
    final receipt = store.loadLatest();
    if (!mounted || receipt == null) return;

    final projectId = widget.bundle.dashboardController.state.projectId?.trim();
    if (projectId == null ||
        projectId.isEmpty ||
        receipt.projectId != projectId) {
      return;
    }

    setState(() {
      _acceptanceReceipt = receipt;
      _installAttempted = receipt.installAttempted;
      _installerOpened = receipt.installerOpened;
      if (receipt.failureStage == WorkshopDeviceAcceptanceFailureStage.build) {
        _apkInstallationVerificationPassed = false;
      }
    });
  }

  Future<WorkshopDeviceAcceptanceReceipt> _createDeviceAcceptanceReceipt({
    required bool? generatedAppOpened,
  }) async {
    final dashboard = widget.bundle.dashboardController.state;
    final priorAcceptance = WorkshopDeviceAcceptanceScope.forProject(
      receipt: _acceptanceReceipt,
      projectId: dashboard.projectId,
    );
    final execution = widget.executionController.state;
    final inference = _currentInferenceResult;
    final build = _buildResult;
    final packageInfo = await PackageInfo.fromPlatform();
    final hostVersion = '${packageInfo.version}+${packageInfo.buildNumber}';
    final artifactSha = await WorkshopArtifactDigest.sha256File(
      build?.artifactPath,
    );
    final plan = _activePlan;
    final completedProject =
        plan != null &&
        plan.tasks.isNotEmpty &&
        plan.tasks.every((task) => task.completed);

    final classification = WorkshopDeviceAcceptanceClassifier.classify(
      executionStatus: execution.status,
      executionError: execution.error,
      inferenceResult: inference,
      buildResult: build,
      buildVerified:
          _hasVerifiedArtifact && _apkInstallationVerificationPassed != false,
      installAttempted: _installAttempted,
      installerOpened: _installerOpened,
      generatedAppOpened: generatedAppOpened,
    );

    return WorkshopDeviceAcceptanceReceipt(
      recordedAtUtc: DateTime.now().toUtc(),
      status: classification.status,
      failureStage: classification.failureStage,
      hostVersion: hostVersion,
      hostCommitSha: WorkshopHostBuildIdentity.commitSha,
      platform: defaultTargetPlatform.name,
      projectId: dashboard.projectId?.trim() ?? '',
      requestId: dashboard.requestId?.trim() ?? '',
      modelAssignments: Map<String, String>.unmodifiable(<String, String>{
        for (final assignment in widget.modelAssignments)
          assignment.role.id: assignment.modelId,
      }),
      promptSha256: WorkshopAcceptanceFingerprint.sha256Text(plan?.goal),
      completedTasks: dashboard.completedTasks,
      totalTasks: dashboard.totalTasks,
      executionStatus: execution.status.name,
      reviewApproved:
          inference?.review.approved ?? (completedProject ? true : null),
      reviewSummary:
          inference?.review.summary.trim() ?? priorAcceptance?.reviewSummary,
      reviewFindings: List<String>.unmodifiable(
        inference?.review.findings ??
            priorAcceptance?.reviewFindings ??
            const <String>[],
      ),
      reviewWarnings: List<String>.unmodifiable(
        inference?.review.warnings ??
            priorAcceptance?.reviewWarnings ??
            const <String>[],
      ),
      stagedDiffSha256: inference == null
          ? priorAcceptance?.stagedDiffSha256
          : WorkshopAcceptanceFingerprint.sha256Text(
              inference.proposal.changes
                  .map(
                    (change) => <String, Object?>{
                      'path': change.path,
                      'type': change.type.name,
                      'before': change.beforeContent,
                      'after': change.afterContent,
                    },
                  )
                  .toList(growable: false)
                  .toString(),
            ),
      validationValid:
          inference?.validation?.valid ?? (completedProject ? true : null),
      buildStatus: build?.status.name,
      formatPassed: build?.formatPassed,
      analysisPassed: build?.analysisPassed,
      testsPassed: build?.testsPassed,
      artifactSha256: artifactSha,
      installAttempted: _installAttempted,
      installerOpened: _installerOpened,
      generatedAppOpened: generatedAppOpened,
    );
  }

  Future<void> _persistDeviceAcceptance({
    required bool? generatedAppOpened,
  }) async {
    final receipt = await _createDeviceAcceptanceReceipt(
      generatedAppOpened: generatedAppOpened,
    );
    final store = await WorkshopDeviceAcceptanceStore.open();
    await store.save(receipt);
    if (!mounted) return;

    setState(() => _acceptanceReceipt = receipt);
    RuntimeEventLog.instance.emit(
      '[WORKSHOP_DEVICE_ACCEPTANCE] '
      'status=${receipt.status.name} '
      'failure_stage=${receipt.failureStage.name} '
      'completed_tasks=${receipt.completedTasks} '
      'total_tasks=${receipt.totalTasks} '
      'install_attempted=${receipt.installAttempted} '
      'installer_opened=${receipt.installerOpened} '
      'app_opened=${receipt.generatedAppOpened?.toString() ?? 'unknown'} '
      'host_commit=${receipt.hostCommitSha} '
      'artifact_sha=${receipt.artifactSha256 ?? 'none'}',
    );
  }

  Future<void> _confirmGeneratedAppOpened(bool opened) async {
    await _persistDeviceAcceptance(generatedAppOpened: opened);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          opened
              ? 'Accettazione fisica registrata: app generata avviata.'
              : 'Accettazione fisica registrata: problema di avvio.',
        ),
      ),
    );
  }

  Future<void> _copyDeviceAcceptanceReport() async {
    final receipt = await _createDeviceAcceptanceReceipt(
      generatedAppOpened: _acceptanceReceipt?.generatedAppOpened,
    );
    final store = await WorkshopDeviceAcceptanceStore.open();
    await store.save(receipt);
    await Clipboard.setData(ClipboardData(text: receipt.toPrettyJson()));
    if (!mounted) return;
    setState(() => _acceptanceReceipt = receipt);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Report di accettazione copiato.')),
    );
  }

  /// Shows durable, privacy-safe feedback beside the gate export button.
  bool _reportGateEvidenceCopyStatus(
    String message, {
    required String? projectId,
    required String? taskId,
  }) {
    if (!mounted) return false;
    final feedback = WorkshopGateEvidenceCopyFeedback(
      projectId: projectId?.trim() ?? '',
      taskId: taskId?.trim() ?? '',
      message: message,
    );
    if (!feedback.isFor(
      projectId: widget.bundle.dashboardController.state.projectId,
      taskId: _activeTaskId,
    )) {
      return false; // Copy finished after the active project/task changed.
    }
    setState(() => _gateEvidenceCopyStatus = feedback);
    return true;
  }

  /// Copies rejected source only after explicit owner action; never publishes
  /// source to Diagnostics or a repository.
  Future<void> _copyGateEvidence() async {
    final projectId = widget.bundle.dashboardController.state.projectId;
    final taskId = _activeTaskId;
    bool report(String message) => _reportGateEvidenceCopyStatus(
      message,
      projectId: projectId,
      taskId: taskId,
    );
    final handle = _currentHandle;
    final result = _currentInferenceResult;
    if (handle == null || result == null) {
      report(
        'Nessuna evidenza legata al task attivo. Riapri il progetto salvato.',
      );
      return;
    }

    try {
      final evidence = WorkshopGateEvidenceExport.encode(
        projectId: handle.plan.id,
        taskRequestId: handle.session.context.request.id,
        result: result,
      );
      await Clipboard.setData(ClipboardData(text: evidence));
      if (!report(
        'Copia richiesta agli appunti Android (${evidence.length} caratteri). '
        'Incolla in un editor per verificare il contenuto.',
      )) {
        return; // Do not show a stale Snackbar after a project switch.
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Evidenze del gate inviate agli appunti.')),
      );
    } on StateError catch (error) {
      report(
        WorkshopGateEvidenceExport.failureExplanation(error),
      );
    } on PlatformException {
      report(
        'Android non ha confermato la copia delle evidenze. '
        'Usa il report accettazione per la diagnosi.'
      );
    } on MissingPluginException {
      report(
        'Appunti non disponibili su questa piattaforma. '
        'Usa il report accettazione per la diagnosi.',
      );
    } catch (error) {
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_GATE_EXPORT_FAILED] error_type=${error.runtimeType}',
      );
      report(
        WorkshopGateEvidenceExport.failureExplanation(error),
      );
    }
  }

  String? get _activeTaskId =>
      widget.bundle.dashboardController.state.activeTaskId?.trim();

  WorkshopProjectPlan? get _activePlan {
    final requestId = widget.bundle.dashboardController.state.requestId?.trim();
    if (requestId == null || requestId.isEmpty) return null;
    return widget.bundle.dashboardController.engine.planOf(requestId);
  }

  bool get _projectReadyForBuild {
    final state = widget.bundle.dashboardController.state;
    final activeTaskId = state.activeTaskId?.trim();
    if (state.requestId == null ||
        state.requestId!.trim().isEmpty ||
        (activeTaskId != null && activeTaskId.isNotEmpty)) {
      return false;
    }
    final plan = _activePlan;
    return plan != null &&
        plan.isComplete &&
        plan.tasks.isNotEmpty &&
        plan.tasks.every((task) => task.completed);
  }

  WorkshopProductionTaskHandle? get _currentHandle {
    final handle = widget.executionController.state.handle;
    final activeTaskId = _activeTaskId;
    if (handle == null ||
        activeTaskId == null ||
        handle.taskId != activeTaskId) {
      return null;
    }
    return handle;
  }

  WorkshopTaskInferenceResult? get _currentInferenceResult =>
      _currentHandle == null ? null : widget.executionController.state.result;

  bool get _hasVerifiedArtifact {
    final result = _buildResult;
    return result != null &&
        _repairPreparer.planner.assess(result).isVerifiedSuccess;
  }

  bool get _hasFinalBuildException =>
      _finalBuildAttemptGate.failureFor(_activePlan?.id) != null;

  bool get _hasFailedFinalBuild {
    final result = _buildResult;
    return result != null &&
        !_repairPreparer.planner.assess(result).isVerifiedSuccess;
  }

  @override
  Widget build(BuildContext context) {
    final execution = widget.executionController.state;
    final productionBusy = _mutationBusy || execution.isRunning;

    return Scaffold(
      body: SafeArea(
        top: false,
        left: false,
        right: false,
        child: WorkshopConversationSelection(
          child: WorkshopDashboardPage(
            emissionController: _emissions,
            dashboardController: widget.bundle.dashboardController,
            chatController: widget.chatController,
            closeProjectForNewConversation: _closeProjectForNewConversation,
            openProjects: _openSavedProjects,
            savePendingPrompt: widget.recoveryCoordinator == null
                ? null
                : (instruction, title) =>
                      widget.recoveryCoordinator!.savePendingPrompt(
                        instruction: instruction,
                        title: title,
                      ),
            savePendingDraft: widget.recoveryCoordinator == null
                ? null
                : (draft) => widget.recoveryCoordinator!.savePendingPrompt(
                    instruction: draft.instruction,
                    title: draft.title,
                    workspaceProjectId: draft.workspaceProjectId,
                  ),
            loadPendingPrompt: widget.recoveryCoordinator?.loadPendingPrompt,
            loadSavedDrafts: widget.recoveryCoordinator?.listSavedDrafts,
            startNewDraftScope: widget.startNewDraftScope,
            clearPendingPrompt: widget.recoveryCoordinator?.clearPendingPrompt,
            persistCurrentProject: widget.recoveryCoordinator == null
                ? null
                : () => widget.recoveryCoordinator!.saveCurrent(
                    widget.bundle.dashboardController,
                  ),
            modelAssignments: widget.modelAssignments,
            productionBusy: productionBusy,
            localOnly: widget.localOnly,
            openEmittedApp: widget.openEmittedApp,
            revealEmittedApp: widget.revealEmittedApp,
          ),
        ),
      ),
      bottomNavigationBar: _buildProductionControls(context),
    );
  }

  Widget _buildProductionControls(BuildContext context) {
    final execution = widget.executionController.state;
    final activeTaskId = _activeTaskId;
    final hasPreparedTask = activeTaskId != null && activeTaskId.isNotEmpty;
    final handle = _currentHandle;
    final result = _currentInferenceResult;

    if (!hasPreparedTask && !_projectReadyForBuild && _buildResult == null) {
      return const SizedBox.shrink();
    }

    final lifecycleError = execution.error;
    final shownError =
        _error ??
        _finalBuildAttemptGate.failureFor(_activePlan?.id) ??
        (lifecycleError == null
            ? null
            : 'Esecuzione non riuscita: $lifecycleError');

    return SafeArea(
      top: false,
      child: Material(
        elevation: 8,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (shownError != null) ...<Widget>[
                Text(
                  shownError,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _mutationBusy ? null : _copyDeviceAcceptanceReport,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: const Text('Copia report accettazione'),
                ),
                const SizedBox(height: 8),
              ],
              if (result != null &&
                  (!result.review.approved || result.validation?.valid == false)) ...<Widget>[
                OutlinedButton.icon(
                  onPressed: (_mutationBusy || execution.isRunning)
                      ? null
                      : _copyGateEvidence,
                  icon: const Icon(Icons.code_outlined),
                  label: const Text('Copia evidenze del gate (codice)'),
                ),
                const SizedBox(height: 8),
                if (_gateEvidenceCopyStatus?.isFor(
                      projectId: widget.bundle.dashboardController.state.projectId,
                      taskId: _activeTaskId,
                    ) ??
                    false) ...<Widget>[
                  SelectableText(
                    _gateEvidenceCopyStatus!.message,
                    key: const Key('workshopGateEvidenceCopyStatus'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                ],
              ],
              if (_hasVerifiedArtifact) ...<Widget>[
                Text(
                  'App verificata pronta: ${_buildResult!.artifactPath}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                if (!kIsWeb &&
                    defaultTargetPlatform ==
                        TargetPlatform.android) ...<Widget>[
                  OutlinedButton.icon(
                    onPressed: _mutationBusy ? null : _installVerifiedArtifact,
                    icon: const Icon(Icons.install_mobile_outlined),
                    label: const Text('Installa APK'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _mutationBusy ? null : _shareVerifiedArtifact,
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('Condividi APK'),
                  ),
                  if (_installerOpened &&
                      _acceptanceReceipt?.generatedAppOpened ==
                          null) ...<Widget>[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: _mutationBusy
                              ? null
                              : () => _confirmGeneratedAppOpened(true),
                          icon: const Icon(Icons.check_circle_outline),
                          label: const Text('App generata avviata'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _mutationBusy
                              ? null
                              : () => _confirmGeneratedAppOpened(false),
                          icon: const Icon(Icons.error_outline),
                          label: const Text('Problema all’avvio'),
                        ),
                      ],
                    ),
                  ],
                  if (_acceptanceReceipt != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Accettazione dispositivo: '
                      '${_acceptanceReceipt!.status.name} / '
                      '${_acceptanceReceipt!.failureStage.name}',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _mutationBusy
                          ? null
                          : _copyDeviceAcceptanceReport,
                      icon: const Icon(Icons.copy_all_outlined),
                      label: const Text('Copia report accettazione'),
                    ),
                  ],
                ],
                const SizedBox(height: 8),
              ],
              if (_mutationBusy)
                const FilledButton(
                  onPressed: null,
                  child: Text('Cantiere in esecuzione…'),
                )
              else if (execution.isRunning)
                FilledButton.icon(
                  onPressed:
                      execution.status ==
                          WorkshopProductionExecutionStatus.cancelling
                      ? null
                      : widget.executionController.cancel,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(
                    execution.status ==
                            WorkshopProductionExecutionStatus.cancelling
                        ? 'Annullamento in corso…'
                        : 'Annulla esecuzione',
                  ),
                )
              else if (handle != null && result?.readyForApproval == true)
                FilledButton.icon(
                  onPressed: _reviewChanges,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('Rivedi, approva e continua'),
                )
              else if (hasPreparedTask && execution.canRetry)
                FilledButton.icon(
                  onPressed: () => _runPreparedTask(retry: true),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Riprova task'),
                )
              else if (hasPreparedTask &&
                  execution.status == WorkshopProductionExecutionStatus.idle)
                FilledButton.icon(
                  onPressed: _runPreparedTask,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Esegui task'),
                )
              else if (_projectReadyForBuild &&
                  !_hasVerifiedArtifact &&
                  (_hasFailedFinalBuild || _hasFinalBuildException))
                FilledButton.icon(
                  onPressed: _retryFinalBuildOnly,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Riprova solo build'),
                )
              else if (_projectReadyForBuild && _buildResult == null)
                FilledButton.icon(
                  onPressed: _buildCompletedProject,
                  icon: const Icon(Icons.android),
                  label: Text(workshopBuildActionLabel(defaultTargetPlatform)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Route-local, project-scoped latch for exceptions before a final build
/// result is available. Normal repair results still use the existing bounded
/// repair policy. An exception is never another automatic attempt.
final class WorkshopFinalBuildAttemptGate {
  final Map<String, String> _failures = <String, String>{};

  String? failureFor(String? projectId) => _failures[projectId];

  void recordFailure(String projectId, String message) {
    _failures[projectId] = message;
  }

  void clearFailure(String projectId) => _failures.remove(projectId);

  bool canAutoBuild({
    required String? projectId,
    required bool projectReadyForBuild,
    required bool hasBuildResult,
  }) =>
      projectId != null &&
      projectReadyForBuild &&
      !hasBuildResult &&
      failureFor(projectId) == null;
}

abstract final class WorkshopFinalBuildRetryPolicy {
  static bool canRetry({
    required bool projectReadyForBuild,
    required bool hasBuildResult,
    required bool hasVerifiedArtifact,
    required bool isBusy,
  }) {
    return projectReadyForBuild &&
        hasBuildResult &&
        !hasVerifiedArtifact &&
        !isBusy;
  }
}

/// Pure guard for project-authorized autonomous continuation.
///
/// This predicate never mutates state. It intentionally requires all four
/// independent facts before the UI can record a task-level approval:
/// project owner authorization, successful execution, Reviewer/validation
/// readiness and a WorkspaceSession still parked at the validation boundary.
/// Guards the boundary between a freshly prepared project and the long-lived
/// execution controller owned above the Cantiere route.
///
/// A terminal execution from another project is stale UI/runtime state and must
/// never turn a new approved project into a "Riprova task" action. A terminal
/// execution belonging to the same project remains retryable and is preserved.
abstract final class WorkshopProductionExecutionAffinity {
  static bool isStaleForProject({
    required String? projectId,
    required String? executionProjectId,
    required WorkshopProductionExecutionStatus executionStatus,
    required bool executionIsRunning,
  }) {
    final normalizedProjectId = projectId?.trim();
    final normalizedExecutionProjectId = executionProjectId?.trim();

    if (normalizedProjectId == null ||
        normalizedProjectId.isEmpty ||
        normalizedExecutionProjectId == null ||
        normalizedExecutionProjectId.isEmpty) {
      return false;
    }

    if (executionIsRunning ||
        executionStatus == WorkshopProductionExecutionStatus.idle) {
      return false;
    }

    return normalizedExecutionProjectId != normalizedProjectId;
  }
}

abstract final class WorkshopProductionAutonomyPolicy {
  static bool canAutoApply({
    required bool projectApproved,
    required WorkshopProductionExecutionStatus executionStatus,
    required bool inferenceReadyForApproval,
    required WorkspaceSessionStatus? sessionStatus,
  }) {
    return projectApproved &&
        executionStatus == WorkshopProductionExecutionStatus.succeeded &&
        inferenceReadyForApproval &&
        sessionStatus == WorkspaceSessionStatus.validation;
  }
}

enum WorkshopProductionUiAction { run, review, apply, build, none }

final class WorkshopProductionActionState {
  const WorkshopProductionActionState({
    required this.action,
    required this.label,
    required this.icon,
    required this.enabled,
  });

  final WorkshopProductionUiAction action;
  final String label;
  final IconData icon;
  final bool enabled;

  static WorkshopProductionActionState resolve({
    required bool hasPreparedTask,
    required bool hasBoundHandle,
    required bool inferenceReadyForApproval,
    required WorkspaceSessionStatus? sessionStatus,
    required bool projectReadyForBuild,
    required bool isBusy,
  }) {
    if (isBusy) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.none,
        label: 'Cantiere in esecuzione…',
        icon: Icons.hourglass_top,
        enabled: false,
      );
    }
    if (!hasPreparedTask && projectReadyForBuild) {
      return WorkshopProductionActionState(
        action: WorkshopProductionUiAction.build,
        label: workshopBuildActionLabel(defaultTargetPlatform),
        icon: Icons.android,
        enabled: true,
      );
    }
    if (!hasPreparedTask) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.none,
        label: 'Nessun task preparato',
        icon: Icons.info_outline,
        enabled: false,
      );
    }
    if (!hasBoundHandle) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.run,
        label: 'Esegui task',
        icon: Icons.play_arrow,
        enabled: true,
      );
    }
    if (sessionStatus == WorkspaceSessionStatus.approved) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.apply,
        label: 'Applica modifiche approvate',
        icon: Icons.done_all,
        enabled: true,
      );
    }
    if (sessionStatus == WorkspaceSessionStatus.completed) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.none,
        label: 'Task completato',
        icon: Icons.check_circle_outline,
        enabled: false,
      );
    }
    if (sessionStatus == WorkspaceSessionStatus.blocked ||
        sessionStatus == WorkspaceSessionStatus.cancelled) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.none,
        label: 'Task bloccato',
        icon: Icons.block,
        enabled: false,
      );
    }
    if (inferenceReadyForApproval &&
        sessionStatus == WorkspaceSessionStatus.validation) {
      return const WorkshopProductionActionState(
        action: WorkshopProductionUiAction.review,
        label: 'Rivedi e decidi',
        icon: Icons.fact_check_outlined,
        enabled: true,
      );
    }
    return const WorkshopProductionActionState(
      action: WorkshopProductionUiAction.none,
      label: 'Task non pronto per approvazione',
      icon: Icons.pending_outlined,
      enabled: false,
    );
  }
}
String workshopBuildActionLabel(TargetPlatform platform) =>
    platform == TargetPlatform.android ? 'Genera APK finale' : 'Genera app finale';

WorkshopBuildTarget workshopBuildTargetForPlatform(
  TargetPlatform platform, {
  bool isWeb = false,
}) {
  if (isWeb) return WorkshopBuildTarget.web;
  return switch (platform) {
    TargetPlatform.windows => WorkshopBuildTarget.windows,
    TargetPlatform.linux => WorkshopBuildTarget.linux,
    TargetPlatform.macOS => WorkshopBuildTarget.macos,
    TargetPlatform.iOS => WorkshopBuildTarget.ios,
    TargetPlatform.android || TargetPlatform.fuchsia => WorkshopBuildTarget.android,
  };
}
