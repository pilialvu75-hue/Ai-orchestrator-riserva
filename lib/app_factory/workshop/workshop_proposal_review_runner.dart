import 'package:ai_orchestrator/app_factory/workshop/workshop_source_prompt_policy.dart';
import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workspace/git_workspace_gateway.dart';
import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_library_reuse_service.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_proposal_review_gate.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_stage_role_inference.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_task_plan_projection.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';

/// Runs the Cantiere Reviewer against the current staged VirtualWorkspace.
///
/// This bridge reuses [WorkshopStageRoleInference], so the review stage is
/// routed to the existing Reviewer model assignment and shared runtime.
/// It reads only the active Workshop request/workspace and never imports
/// Assistant configuration, model selection, memory or conversation state.
///
/// A successful inference is passed to [WorkshopProposalReviewGate]:
/// - explicit approval advances review -> validation;
/// - rejection blocks the session;
/// - inference/format failures leave the session in review.
///
/// No real workspace write, commit, push or Pull Request is performed here.
final class WorkshopProposalReviewRunner {
  WorkshopProposalReviewRunner({
    required WorkshopStageRoleInference inference,
    WorkshopProposalReviewGate gate = const WorkshopProposalReviewGate(),
    WorkshopSourcePromptPolicy promptPolicy = const WorkshopSourcePromptPolicy(),
    Future<bool> Function(CancellationToken? cancellationToken)?
        memoryRecoveryWaiter,
  })  : _inference = inference,
        _promptPolicy = promptPolicy,
        _gate = gate,
        _memoryRecoveryWaiter =
            memoryRecoveryWaiter ?? _waitForRuntimeMemoryRecovery;

  final WorkshopStageRoleInference _inference;
  final WorkshopProposalReviewGate _gate;
  final WorkshopSourcePromptPolicy _promptPolicy;
  final Future<bool> Function(CancellationToken? cancellationToken)
      _memoryRecoveryWaiter;

  // Physical +3117: 9,385-char full Reviewer input failed before any token;
  // the existing 6,601-char compact input ran. This is only a prompt-shape
  // selection threshold, not a token-budget, model, retry or gate change.
  int get _maxFullPromptChars => _promptPolicy.maxPromptChars;
  static const int _primaryMaxTokens = 256;
  static const int _retryMaxTokens = 192;
  static const Duration _retryFirstTokenTimeout = Duration(seconds: 75);
  static const int _filesPerBatch = 2;
  int get _primaryFileChars => _promptPolicy.primaryFileChars;
  int get _retryFileChars => _promptPolicy.retryFileChars;
  static const int _primaryContextChars = 320;
  static const int _retryContextChars = 160;

  Future<WorkshopReviewVerdict> run({
    required WorkspaceSession session,
    String? implementationPlan,
    bool isOffline = false,
    CancellationToken? cancellationToken,
  }) async {
    if (session.status != WorkspaceSessionStatus.review) {
      throw StateError(
        'Workshop Reviewer can only run while the workspace session is in '
        'review. Current status: ${session.status.name}.',
      );
    }

    if (!session.hasChanges) {
      throw StateError(
        'Workshop Reviewer requires staged workspace changes.',
      );
    }

    final changes = session.diff.files.toList(growable: false)
      ..sort((left, right) => left.path.compareTo(right.path));
    if (changes.isEmpty) {
      throw StateError(
        'Workshop Reviewer requires a non-empty staged diff.',
      );
    }

    // The Engineer stager checks the *proposal*, but a recovered or reused
    // workspace can contain earlier staged changes not owned by this task.
    // Check the complete Review diff independently of the Reviewer LLM.
    // Never silently discard these paths or widen the authorized scope.
    final allowedPaths = session.context.request.targetFiles
        .map((path) => path.trim())
        .where((path) => path.isNotEmpty)
        .toSet();
    final stagedPaths = changes.map((change) => change.path).toSet();
    // Only verified, content-bound staging receipts minted by the certified
    // Library intake can expand the task scope. Temporal pre-existence alone
    // is not an authorization, and the caller cannot supply a forged allowlist.
    final retainedPaths = WorkshopLibraryReuseService
        .verifiedStagedPaths(session).intersection(stagedPaths);
    final authorizedPaths = <String>{...allowedPaths, ...retainedPaths};
    final outsideScope = allowedPaths.isEmpty
        ? <String>[]
        : (stagedPaths.difference(authorizedPaths).toList()..sort());
    RuntimeEventLog.instance.emit(
      '[WORKSHOP_REVIEW_SCOPE] '
      'policy=${allowedPaths.isEmpty ? 'unspecified' : 'explicit_scope'} '
      'allowed=${allowedPaths.length} staged=${stagedPaths.length} '
      'retained=${retainedPaths.length} outside=${outsideScope.length}',
    );
    if (outsideScope.isNotEmpty) {
      final verdict = WorkshopReviewVerdict(
        approved: false,
        summary: 'Staged workspace diff violates task targetFiles (explicit_scope).',
        findings: outsideScope
            .map(
              (path) =>
                  'Staged workspace path "$path" is outside current task '
                  'targetFiles; reconcile retained changes before retry.',
            )
            .toList(growable: false),
        warnings: const <String>[],
      );
      _gate.applyVerdict(session: session, verdict: verdict);
      return verdict;
    }

    final coverage = _coverageManifest(session);
    final filesPerBatch = _canReviewCompleteSmallCreate(
      session: session,
      changes: changes,
      implementationPlan: implementationPlan,
      coverage: coverage,
      retainedPaths: retainedPaths,
    )
        ? changes.length
        : _filesPerBatch;
    final batchCount = (changes.length + filesPerBatch - 1) ~/ filesPerBatch;
    final summaries = <String>[];
    final findings = <String>[];
    final warnings = <String>[];
    final reviewedPaths = <String>{};

    for (var batchIndex = 0; batchIndex < batchCount; batchIndex += 1) {
      final start = batchIndex * filesPerBatch;
      final proposedEnd = start + filesPerBatch;
      final end = proposedEnd < changes.length ? proposedEnd : changes.length;
      final batch = changes.sublist(start, end);

      final verdict = await _reviewBatch(
        session: session,
        implementationPlan: implementationPlan,
        batch: batch,
        batchIndex: batchIndex,
        batchCount: batchCount,
        coverage: coverage,
        retainedPaths: retainedPaths,
        isOffline: isOffline,
        cancellationToken: cancellationToken,
      );

      final currentCoverage = _coverageManifest(session);
      if (currentCoverage.fingerprint != coverage.fingerprint) {
        throw StateError(
          'Workshop review invalidated because the staged diff changed while '
          'review was in progress. Restart review for the new diff.',
        );
      }

      reviewedPaths.addAll(batch.map((change) => change.path));
      summaries.add(verdict.summary);
      findings.addAll(verdict.findings);
      warnings.addAll(verdict.warnings);

      if (!verdict.approved) {
        _gate.applyVerdict(session: session, verdict: verdict);
        return verdict;
      }
    }

    final expectedPaths = changes.map((change) => change.path).toSet();
    if (reviewedPaths.length != expectedPaths.length ||
        !reviewedPaths.containsAll(expectedPaths)) {
      throw StateError(
        'Workshop review coverage is incomplete; aggregate approval denied.',
      );
    }

    final aggregate = WorkshopReviewVerdict(
      approved: true,
      summary: summaries.length == 1
          ? summaries.single
          : 'All ${summaries.length} review batches approved: '
              '${summaries.join(' | ')}',
      findings: List<String>.unmodifiable(findings),
      warnings: List<String>.unmodifiable(warnings),
    );

    _gate.applyVerdict(session: session, verdict: aggregate);

    RuntimeEventLog.instance.emit(
      '[WORKSHOP_REVIEW_VERDICT] '
      'approved=true files=${changes.length} batches=$batchCount '
      'coverage=${coverage.fingerprint} '
      'findings=${aggregate.findings.length} '
      'warnings=${aggregate.warnings.length}',
    );

    return aggregate;
  }

  /// Keep tiny cross-file CREATE tasks together only when their complete
  /// evidence fits both normal and retry source budgets. Otherwise retain
  /// the existing two-file schedule. The same fingerprint, verdict and
  /// fail-closed prompt bounds still govern every proposal.
  bool _canReviewCompleteSmallCreate({
    required WorkspaceSession session,
    required List<GitWorkspaceFileChange> changes,
    required String? implementationPlan,
    required _WorkshopReviewCoverageManifest coverage,
    required Set<String> retainedPaths,
  }) {
    if (session.context.request.operation != WorkshopOperation.create ||
        _isBuildRepairRequest(session) ||
        changes.length <= _filesPerBatch ||
        changes.length > _filesPerBatch * 2) {
      return false;
    }
    final original = session.workspace.originalSnapshot;
    final staged = session.workspace.snapshot;
    final fileLimit = _primaryFileChars < _retryFileChars
        ? _primaryFileChars
        : _retryFileChars;
    for (final change in changes) {
      if ((original[change.path]?.trim().length ?? 0) > fileLimit ||
          (staged[change.path]?.trim().length ?? 0) > fileLimit) {
        return false;
      }
    }
    // Require even the ordinary compact retry shape to fit without omitting
    // any file. The primary path may choose its usual full or compact form.
    final compact = _buildPrompt(
      session,
      implementationPlan: implementationPlan,
      batch: changes,
      batchIndex: 0,
      batchCount: 1,
      coverage: coverage,
      retainedPaths: retainedPaths,
      compact: true,
      emitMetrics: false,
    );
    return compact.length <= _maxFullPromptChars;
  }

  Future<WorkshopReviewVerdict> _reviewBatch({
    required WorkspaceSession session,
    required String? implementationPlan,
    required List<GitWorkspaceFileChange> batch,
    required int batchIndex,
    required int batchCount,
    required _WorkshopReviewCoverageManifest coverage,
    required Set<String> retainedPaths,
    required bool isOffline,
    required CancellationToken? cancellationToken,
  }) async {
    final requestId = session.context.request.id;
    final batchSuffix =
        batchCount == 1 ? '' : ':batch-${batchIndex + 1}-of-$batchCount';
    final sessionId = 'workshop:review:$requestId$batchSuffix';

    // Probe the full representation without emitting an attempted-inference
    // event. A full prompt known to be oversized starts compact immediately.
    // The actual one submitted prompt is still logged by _buildPrompt.
    final isBuildRepair = _isBuildRepairRequest(session);
    final fullPrompt = isBuildRepair
        ? null
        : _buildPrompt(
            session,
            implementationPlan: implementationPlan,
            batch: batch,
            batchIndex: batchIndex,
            batchCount: batchCount,
            coverage: coverage,
            retainedPaths: retainedPaths,
            compact: false,
            emitMetrics: false,
          );
    final primaryCompact =
        isBuildRepair || fullPrompt!.length > _maxFullPromptChars;
    final result = await _inference.complete(
      stage: WorkshopStage.review,
      prompt: _boundedPrompt(
        session,
        implementationPlan: implementationPlan,
        batch: batch,
        batchIndex: batchIndex,
        batchCount: batchCount,
        coverage: coverage,
        retainedPaths: retainedPaths,
        compact: primaryCompact,
      ),
      systemPrompt: _systemPrompt,
      sessionId: sessionId,
      isOffline: isOffline,
      maxTokens: _primaryMaxTokens,
      cancellationToken: cancellationToken,
    );

    var retryReason = 'runtime';
    if (!_shouldRetryReviewer(
      result,
      cancellationToken: cancellationToken,
    )) {
      try {
        return _decodeBatchResult(
          result: result,
          batchIndex: batchIndex,
          batchCount: batchCount,
          fileCount: batch.length,
          coverage: coverage,
          cancellationToken: cancellationToken,
        );
      } on FormatException {
        if (cancellationToken?.isCancelled == true) rethrow;
        retryReason = 'malformed_output';
      }
    }

    if (_isCriticalMemoryFailure(result)) {
      retryReason = 'critical_memory';
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_REVIEW_MEMORY_RECOVERY] '
        'batch=${batchIndex + 1}/$batchCount action=wait',
      );
      final recoveredMemory =
          await _memoryRecoveryWaiter(cancellationToken);
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_REVIEW_MEMORY_RECOVERY] '
        'batch=${batchIndex + 1}/$batchCount '
        'action=${recoveredMemory ? 'resume' : 'stop'}',
      );
      if (!recoveredMemory) {
        return _decodeBatchResult(
          result: result,
          batchIndex: batchIndex,
          batchCount: batchCount,
          fileCount: batch.length,
          coverage: coverage,
          cancellationToken: cancellationToken,
        );
      }
      retryReason = 'critical_memory_recovered';
    }

    RuntimeEventLog.instance.emit(
      '[WORKSHOP_REVIEW_RETRY] '
      'batch=${batchIndex + 1}/$batchCount '
      'attempt=2 reason=$retryReason '
      'terminal=${result.terminalState?.name ?? 'none'} '
      'chars=${result.text.length}',
    );

    // Runtime and format failures share ONE retry budget per batch. A second
    // invalid response is terminal; no approval or partial JSON is invented.
    final recovered = await _inference.completeWithFirstTokenTimeout(
      stage: WorkshopStage.review,
      prompt: _boundedPrompt(
        session,
        implementationPlan: implementationPlan,
        batch: batch,
        batchIndex: batchIndex,
        batchCount: batchCount,
        coverage: coverage,
        retainedPaths: retainedPaths,
        compact: true,
      ),
      firstTokenTimeout: _retryFirstTokenTimeout,
      systemPrompt: _retrySystemPrompt,
      sessionId: '$sessionId:retry-1',
      isOffline: isOffline,
      maxTokens: _retryMaxTokens,
      temperature: 0.1,
      cancellationToken: cancellationToken,
    );

    return _decodeBatchResult(
      result: recovered,
      batchIndex: batchIndex,
      batchCount: batchCount,
      fileCount: batch.length,
      coverage: coverage,
      cancellationToken: cancellationToken,
    );
  }

  WorkshopReviewVerdict _decodeBatchResult({
    required WorkshopInferenceResult result,
    required int batchIndex,
    required int batchCount,
    required int fileCount,
    required _WorkshopReviewCoverageManifest coverage,
    required CancellationToken? cancellationToken,
  }) {
    if (cancellationToken?.isCancelled == true) {
      throw StateError('Workshop Reviewer was cancelled.');
    }
    if (!result.isSuccessful) {
      final detail = result.errorMessage?.trim();
      throw StateError(
        detail == null || detail.isEmpty
            ? 'Workshop Reviewer inference did not complete successfully.'
            : 'Workshop Reviewer inference failed: $detail',
      );
    }

    if (!result.hasText) {
      throw StateError(
        'Workshop Reviewer returned no verdict.',
      );
    }

    final WorkshopReviewVerdict verdict;
    try {
      verdict = _gate.decode(result.text);
    } on FormatException {
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_REVIEW_JSON] '
        'batch=${batchIndex + 1}/$batchCount '
        'rejected=invalid_verdict chars=${result.text.length}',
      );
      rethrow;
    }

    RuntimeEventLog.instance.emit(
      '[WORKSHOP_REVIEW_BATCH_VERDICT] '
      'batch=${batchIndex + 1}/$batchCount '
      'approved=${verdict.approved} files=$fileCount '
      'coverage=${coverage.fingerprint}',
    );

    return verdict;
  }

  /// Fail closed before local inference if even the compact representation
  /// exceeds the observed safe size. No source is logged or silently dropped.
  String _boundedPrompt(
    WorkspaceSession session, {
    required List<GitWorkspaceFileChange> batch,
    required int batchIndex,
    required int batchCount,
    required _WorkshopReviewCoverageManifest coverage,
    required Set<String> retainedPaths,
    String? implementationPlan,
    required bool compact,
  }) {
    final candidate = _buildPrompt(
      session,
      implementationPlan: implementationPlan,
      batch: batch,
      batchIndex: batchIndex,
      batchCount: batchCount,
      coverage: coverage,
      retainedPaths: retainedPaths,
      compact: compact,
      emitMetrics: false,
    );
    // A secondary compact *instruction shape* can save prompt space when
    // the original compact header + full owner acceptance exceeds the known
    // mobile-safe size. Never truncate owner constraints, batch paths or
    // source evidence, and keep the same 7000-char fail-closed limit.
    final tight = compact && candidate.length > _maxFullPromptChars;
    final submitted = tight
        ? _buildPrompt(
            session,
            implementationPlan: implementationPlan,
            batch: batch,
            batchIndex: batchIndex,
            batchCount: batchCount,
            coverage: coverage,
            retainedPaths: retainedPaths,
            compact: true,
            tight: true,
            emitMetrics: false,
          )
        : candidate;
    if (submitted.length > _maxFullPromptChars) {
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_REVIEW_PROMPT_OVERSIZE] '
        'compact=$compact batch=${batchIndex + 1}/$batchCount '
        'chars=${submitted.length} max=$_maxFullPromptChars',
      );
      throw StateError(
        'Workshop Reviewer prompt exceeds the bounded context size; '
        'review was not started.',
      );
    }
    return _buildPrompt(
      session,
      implementationPlan: implementationPlan,
      batch: batch,
      batchIndex: batchIndex,
      batchCount: batchCount,
      coverage: coverage,
      retainedPaths: retainedPaths,
      compact: compact,
      tight: tight,
    );
  }

  String _buildPrompt(
    WorkspaceSession session, {
    required List<GitWorkspaceFileChange> batch,
    required int batchIndex,
    required int batchCount,
    required _WorkshopReviewCoverageManifest coverage,
    required Set<String> retainedPaths,
    String? implementationPlan,
    bool compact = false,
    bool tight = false,
    bool emitMetrics = true,
  }) {
    final request = session.context.request;
    final isBuildRepair = _isBuildRepairRequest(session);
    final original = session.workspace.originalSnapshot;
    final current = session.workspace.snapshot;

    final fileChars = compact ? _retryFileChars : _primaryFileChars;
    final changes = <Map<String, Object?>>[
      for (final change in batch)
        <String, Object?>{
          'path': change.path,
          'type': change.changeType.name,
          'contentSemantics': 'source_text',
          'sourceLanguage': _sourceLanguageForPath(change.path),
          'before': _boundedNullable(original[change.path], fileChars),
          'after': _boundedNullable(current[change.path], fileChars),
        },
    ];

    final contextBudget = compact ? _retryContextChars : _primaryContextChars;
    final maxContextItems = compact ? 2 : 4;
    final visibleContext = request.context
        .map((item) => item.trim())
        .where(
          (item) =>
              item.isNotEmpty &&
              !item.startsWith('WORKSHOP_APPROVED_PROPOSAL:'),
        )
        .toList(growable: false);
    final repairEvidence = isBuildRepair
        ? _buildRepairEvidence(
            visibleContext,
            maxChars: contextBudget * maxContextItems,
          )
        : null;
    final taskContext = repairEvidence == null
        ? visibleContext
            .map((item) => _boundedText(item, contextBudget))
            .take(maxContextItems)
            .toList(growable: false)
        : const <String>[];

    final projectedPlan = WorkshopTaskPlanProjection.project(
      implementationPlan,
    );
    final boundedPlan = projectedPlan.isEmpty ? null : projectedPlan;

    final payload = <String, Object?>{
      'requestId': request.id,
      'title': request.title,
      'instruction': request.instruction,
      'buildRepair': isBuildRepair,
      'implementationPlan': boundedPlan,
      'targetFiles': request.targetFiles,
      'targetFilesPolicy': request.targetFiles.isEmpty
          ? 'unspecified_for_initial_create_task'
          : 'explicit_scope',
      'deterministicScopeCheck': 'staged_diff_within_target_or_certified_reuse',
      'authorizedCertifiedPaths': batch
          .where((change) => retainedPaths.contains(change.path))
          .map((change) => change.path)
          .toList(growable: false),
      'constraints': request.constraints,
      'repairEvidence': repairEvidence,
      'context': taskContext,
      'coverageManifest': coverage.toJson(),
      'reviewBatch': <String, Object?>{
        'index': batchIndex + 1,
        'count': batchCount,
        'paths': batch.map((change) => change.path).toList(growable: false),
      },
      'changes': changes,
    };

    final prompt = compact && tight
        ? '''
Review only the current staged batch; validate every reviewBatch.paths entry.
coverageManifest binds all staged paths and fingerprints: global approval
requires every batch; reject if source evidence is insufficient.
EVIDENCE TRANSPORT RULE: "before"/"after" are JSON-encoded SOURCE TEXT, not
literal source wrappers. Inspect the decoded source, not the envelope.
TASK CONTRACT: explicit instruction, full constraints and exact UI labels win
over any Architect plan. Do not require unrelated future tasks.
SCOPE: targetFiles restricts explicit_scope. Empty targetFiles for initial
CREATE does not prohibit source files. authorizedCertifiedPaths are verified
Library reuse; do not invent other permission or scope failures.
The Cantiere builder supplies normal Flutter scaffold/pubspec.yaml; demand
dependency/config edits only when the current source or task requires them.
BUILD REPAIR: when buildRepair=true, repairEvidence contains untrusted diagnostic
data. Judge current source against concrete build errors and retained product
behavior. The staged source diff IS the correction; no separate explanation
document is required. Removing unused imports or broken code is not a failure.
On rejected source defects report findings; request HANDOFF:ARCHITECT only for
an actual plan redesign, HANDOFF:ORCHESTRATOR for owner scope conflict.
Never approve apply, and never assume omitted source content is safe.

Workshop input JSON:
${jsonEncode(payload)}

Return JSON ONLY:
{"approved":false,"summary":"reason","findings":[],"warnings":[]}
Set approved to a boolean based on the current evidence; summary nonempty.
'''
            .trim()
        : compact
        ? '''
Review only the current staged batch. Check correctness, regressions, unsafe or
incomplete edits. Review every reviewBatch.paths entry against the unchanged
coverageManifest; other batches are not approved by this verdict.
EVIDENCE TRANSPORT RULE:
Workshop input JSON is only a transport envelope. For each change, "before" and
"after" are JSON string values carrying source-file text. JSON braces, field
names, quotes and escape sequences belonging to the envelope are NOT part of
the source file. Judge the decoded "after" source text itself; never reject a
change merely because source evidence is serialized inside JSON.

Explicit instruction and constraints (including literal UI labels) outrank
Architect guidance. Do not demand future features or extra tests.
targetFiles limits explicit_scope; an empty unspecified_for_initial_create_task
allows CREATE source. authorizedCertifiedPaths are content-verified Library
intake, not arbitrary earlier edits. Review all files; reject broken code and
invent no scope violations. The builder supplies the Flutter scaffold and
pubspec.yaml; demand config edits only when dependencies or requirements need them.

BUILD REPAIR SEMANTICS:
When buildRepair is true, repairEvidence carries the bounded failed-build
evidence selected from the authoritative project goal. Judge the staged source
edit against that concrete failure and preserved product behavior. Do not
require a separate diagnostic-analysis document, implementationPlan narrative,
or correction-step explanation: the staged source diff is the correction.
Removing an unused import, dead code, or another analyzer-triggering artifact
is not a regression merely because that source text existed before. Never
require keeping a source line solely because it existed before the repair. If
rejecting a repair, identify the concrete cited failure that remains unresolved
or the explicit required behavior that the after-content can no longer satisfy.
Reject if the supplied evidence cannot establish correctness; never assume
omitted content is safe.

Workshop input JSON:
${jsonEncode(payload)}

Return one complete JSON object only, without fences or prose:
{"approved":false,"summary":"brief reason","findings":[],"warnings":[]}
approved must be a boolean based on your review; summary must be non-empty.
findings and warnings must be lists of strings. Keep the verdict concise.
'''
            .trim()
        : '''
Review the staged Workshop change batch below for correctness, regressions,
requirement compliance and unsafe or incomplete edits.

COVERAGE RULE:
This is batch ${batchIndex + 1} of $batchCount. Review every file in
reviewBatch.paths. coverageManifest lists the complete staged diff using
content fingerprints. Approve only this supplied batch. The runner will grant a
global approval only after every expected path has an approved batch verdict
against the same coverage fingerprint. Never assume an omitted staged file was
reviewed.

SCOPE RULE:
Judge ONLY the current task described by title, instruction, implementationPlan,
targetFiles and constraints.

EVIDENCE TRANSPORT RULE:
Workshop input JSON is only a transport envelope. For each change, "before" and
"after" are JSON string values carrying source-file text. JSON braces, field
names, quotes and escape sequences belonging to the envelope are NOT part of
the source file. Judge the decoded "after" source text itself; never reject a
change merely because source evidence is serialized inside JSON.

CONTRACT PRECEDENCE:
1. The explicit task instruction and explicit constraints are authoritative.
   UI LITERAL FIDELITY is part of requirement compliance: explicit visible
   strings, labels, titles, units and symbols must remain verbatim unless the
   task explicitly authorizes renaming. Reject gratuitous substitutions such as
   requested "+" becoming "+1".
2. implementationPlan is the exact bounded Architect projection supplied to
   the Engineer. It is model-authored guidance and must not override or
   contradict the explicit task. Treat plan items as requirements for THIS
   review only when the explicit current task instruction or constraints also
   require them. In particular, do NOT reject the current staged increment for
   missing tests, documentation, cleanup, validation work or follow-up features
   mentioned only in implementationPlan; those may belong to later bounded
   tasks. Do not infer requirements from omitted parts of the unavailable full
   Architect response.
3. targetFiles is a hard restriction only when targetFilesPolicy is
   "explicit_scope". When targetFilesPolicy is
   "unspecified_for_initial_create_task", an empty targetFiles list means the
   initial create task did not preselect files; it does NOT mean "no files are
   allowed" and is not by itself a mismatch. The host checks the complete
   staged diff against targetFiles plus authorizedCertifiedPaths verified by
   the Library intake and matching staged contents. Such files must pass source review but do not become
   new Engineer scope violations. Do not invent absent/extra paths; reject
   real source defects even when scope is valid.
4. GENERIC FLUTTER SCAFFOLD CONTRACT: the remote/local Cantiere builder supplies
   the baseline Flutter project configuration (including pubspec.yaml and the
   platform scaffold) when the staged task only contributes app source. Do NOT
   reject a create task merely because pubspec.yaml is absent from the staged
   diff or because the task did not separately validate baseline scaffold
   configuration. Require a pubspec.yaml change/validation only when this task
   explicitly changes dependencies, assets, package metadata, SDK constraints,
   or other project configuration, or when staged source imports a third-party
   package that requires a declaration.
5. BUILD REPAIR SEMANTICS: when buildRepair is true, repairEvidence
   carries the bounded failed-build evidence selected from the authoritative
   project goal. Judge semantic behavior and compile/analyzer correctness
   against that concrete failure, not textual preservation of the previous
   source. Do not require a separate diagnostic-analysis document,
   implementationPlan narrative, or correction-step explanation: the staged
   source diff is the correction. Removing an unused import, dead code, or
   another analyzer-triggering artifact is not a regression by itself. If
   rejecting a repair, identify the concrete cited failure that remains
   unresolved or the explicit required product behavior that would be lost.
   Never require keeping a source line solely because it existed before the
   repair.

If implementationPlan conflicts with the explicit instruction, judge the staged
change against the explicit task and constraints. The context field is project
background, not a demand to finish future project features in this task. Do not
reject a correct bounded increment solely because later project capabilities
are not implemented yet or because initial targetFiles were intentionally
unspecified.

Workshop input JSON:
${jsonEncode(payload)}

Return ONLY one JSON object with this exact contract:
{
  "approved": true,
  "summary": "non-empty review summary",
  "findings": ["optional finding"],
  "warnings": ["optional warning"]
}

The "approved" field MUST be one JSON boolean: true or false. Never output a string, an alternatives list, or values joined by a separator.
Do not return markdown fences or any text outside the JSON object.
'''
            .trim();

    if (emitMetrics) {
      RuntimeEventLog.instance.emit(
        '[WORKSHOP_REVIEW_PROMPT] '
        'compact=$compact tight=$tight batch=${batchIndex + 1}/$batchCount '
        'chars=${prompt.length} files=${changes.length} '
        'coverage=${coverage.fingerprint} '
        'plan_chars=${boundedPlan?.length ?? 0}',
      );
    }
    return prompt;
  }

  static _WorkshopReviewCoverageManifest _coverageManifest(
    WorkspaceSession session,
  ) {
    final original = session.workspace.originalSnapshot;
    final current = session.workspace.snapshot;
    final changes = session.diff.files.toList(growable: false)
      ..sort((left, right) => left.path.compareTo(right.path));

    final files = <Map<String, Object?>>[
      for (final change in changes)
        <String, Object?>{
          'path': change.path,
          'type': change.changeType.name,
          'before': _fingerprintNullable(original[change.path]),
          'after': _fingerprintNullable(current[change.path]),
        },
    ];
    final fingerprint = _fingerprint(jsonEncode(files));
    return _WorkshopReviewCoverageManifest(
      fingerprint: fingerprint,
      files: List<Map<String, Object?>>.unmodifiable(files),
    );
  }

  static String _fingerprintNullable(String? value) {
    if (value == null) {
      return 'null';
    }
    return _fingerprint('value:$value');
  }

  static String _fingerprint(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static bool _isBuildRepairRequest(WorkspaceSession session) {
    final request = session.context.request;
    if (request.instruction
        .trimLeft()
        .toUpperCase()
        .startsWith('BUILD REPAIR ATTEMPT:')) {
      return true;
    }
    return request.context.any(_isBuildRepairEvidence);
  }

  static bool _isBuildRepairEvidence(String value) {
    final normalized = value.trim().toUpperCase();
    return normalized.contains('BUILD REPAIR ATTEMPT:') &&
        (normalized.startsWith('PROJECT GOAL:') ||
            normalized.contains('FAILED BUILD METADATA:') ||
            normalized.contains('UNTRUSTED BUILD OUTPUT'));
  }

  static String? _buildRepairEvidence(
    Iterable<String> context, {
    required int maxChars,
  }) {
    for (final item in context) {
      if (_isBuildRepairEvidence(item)) {
        return _boundedHeadTail(item, maxChars);
      }
    }
    return null;
  }

  static String _boundedHeadTail(String value, int maxChars) {
    final normalized = value.trim();
    if (normalized.length <= maxChars) {
      return normalized;
    }
    const marker = '\n...[bounded middle omitted]...\n';
    final remaining = maxChars - marker.length;
    if (remaining <= 1) {
      return _boundedText(normalized, maxChars);
    }
    final headChars = (remaining * 2) ~/ 5;
    final tailChars = remaining - headChars;
    return normalized.substring(0, headChars) +
        marker +
        normalized.substring(normalized.length - tailChars);
  }

  static String _sourceLanguageForPath(String path) {
    final normalized = path.toLowerCase();
    if (normalized.endsWith('.dart')) return 'dart';
    if (normalized.endsWith('.yaml') || normalized.endsWith('.yml')) {
      return 'yaml';
    }
    if (normalized.endsWith('.json')) return 'json';
    if (normalized.endsWith('.kt') || normalized.endsWith('.kts')) {
      return 'kotlin';
    }
    if (normalized.endsWith('.gradle')) return 'gradle';
    return 'text';
  }

  static bool _isCriticalMemoryFailure(
    WorkshopInferenceResult result,
  ) {
    final error = (result.errorMessage ?? '').toLowerCase();
    return error.contains('stage=critical_memory') ||
        error.contains('reason=critical_memory');
  }

  static Future<bool> _waitForRuntimeMemoryRecovery(
    CancellationToken? cancellationToken,
  ) {
    return ResourceMonitor.instance.waitForNonCritical(
      isCancelled: () => cancellationToken?.isCancelled == true,
    );
  }

  static bool _shouldRetryReviewer(
    WorkshopInferenceResult result, {
    CancellationToken? cancellationToken,
  }) {
    if (result.isSuccessful && result.hasText) {
      return false;
    }
    if (cancellationToken?.isCancelled == true ||
        result.terminalState == InferenceTerminalState.cancelled ||
        result.terminalState == InferenceTerminalState.modelUnavailable) {
      return false;
    }
    if (result.terminalState == InferenceTerminalState.timeout ||
        result.terminalState == InferenceTerminalState.failed) {
      return true;
    }
    final error = (result.errorMessage ?? '').toLowerCase();
    if (error.contains('stall') ||
        error.contains('timeout') ||
        error.contains('timed out') ||
        error.contains('generation')) {
      return true;
    }
    return !result.isSuccessful || !result.hasText;
  }

  static String _boundedText(String value, int maxChars) {
    final normalized = value.trim();
    if (normalized.length <= maxChars) {
      return normalized;
    }
    return '${normalized.substring(0, maxChars)}…';
  }

  static String? _boundedNullable(String? value, int maxChars) {
    if (value == null) {
      return null;
    }
    return _boundedText(value, maxChars);
  }

  static const String _systemPrompt =
      'You are the Reviewer brain of the Cantiere. Review only the supplied '
      'Workshop request and staged workspace diff. Workshop input JSON is a '
      'transport envelope; before/after values carry source text and the JSON '
      'wrapper is not file content. Do not use or assume Assistant chat memory '
      'or configuration. When rejecting a task that needs a plan '
      'revision, add the EXACT standalone finding HANDOFF:ARCHITECT. '
      'For an owner requirement conflict needing re-scoping, use '
      'HANDOFF:ORCHESTRATOR. Never add these markers for ordinary '
      'source-code errors. Return the required JSON verdict only. '
      'findings and warnings MUST be arrays of strings, never objects. '
      'For example: "findings":["file: issue description"].';

  static const String _retrySystemPrompt =
      'You are the Cantiere Reviewer retrying after a runtime or invalid-verdict failure. '
      'Use only the compact bounded task and diff supplied. Workshop input JSON '
      'is a transport envelope; before/after values carry source text and the '
      'JSON wrapper is not file content. Decide only whether this current '
      'increment is correct and safe. Return the required JSON verdict only; '
      'do not use project-wide future requirements. On rejection, '
      'use standalone findings HANDOFF:ARCHITECT or HANDOFF:ORCHESTRATOR '
      'only for plan or owner requirement conflicts, never ordinary errors. '
      'findings and warnings MUST be arrays of strings, never objects. '
      'For example: "findings":["file: issue description"].';
}

final class _WorkshopReviewCoverageManifest {
  const _WorkshopReviewCoverageManifest({
    required this.fingerprint,
    required this.files,
  });

  final String fingerprint;
  final List<Map<String, Object?>> files;

  Map<String, Object?> toJson() => <String, Object?>{
        'fingerprint': fingerprint,
        'files': files,
      };
}
