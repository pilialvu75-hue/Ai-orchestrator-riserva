import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_environment_failure.dart';

/// Configurazione della Flutter SDK locale.
///
/// Il percorso deve puntare a una Flutter SDK già disponibile sul dispositivo
/// o nell'ambiente che ospita il Cantiere.
///
/// Questo provider NON scarica la SDK: la gestione/download della toolchain
/// verrà mantenuta separata dal motore di build.
final class WorkshopLocalBuildConfiguration {
  const WorkshopLocalBuildConfiguration({
    required this.flutterExecutable,
    this.dartExecutable,
    this.environment = const <String, String>{},
    this.timeout = const Duration(minutes: 30),
    this.maxOutputCharacters = 200000,
  }) : assert(maxOutputCharacters >= 256);

  /// Percorso assoluto dell'eseguibile Flutter.
  ///
  /// Esempi:
  /// Linux:
  ///   /data/.../flutter/bin/flutter
  ///
  /// Windows:
  ///   C:\...\flutter\bin\flutter.bat
  ///
  /// Android:
  ///   percorso della toolchain locale eventualmente installata
  ///   dal futuro LocalToolchainManager.
  final String flutterExecutable;

  /// Optional Dart executable. When omitted, the provider first looks for the
  /// Dart binary next to the configured Flutter executable, then falls back to
  /// the host PATH.
  final String? dartExecutable;

  final Map<String, String> environment;

  final Duration timeout;

  /// Per-stream capture budget across all stages, not per output chunk.
  final int maxOutputCharacters;
}

/// Provider di build Flutter locale/offline.
///
/// Responsabilità:
/// - verificare che Flutter sia realmente eseguibile;
/// - verificare il progetto;
/// - eseguire formatter/analyzer/test/build;
/// - raccogliere stdout/stderr/exit code;
/// - individuare l'artifact prodotto;
/// - permettere la cancellazione del processo.
///
/// NON:
/// - scarica la Flutter SDK;
/// - modifica GitHub;
/// - fa commit/push;
/// - decide se applicare le modifiche;
/// - contiene logica LLM.
///
/// Questo è importante: il provider è solo l'esecutore della toolchain.
final class WorkshopLocalBuildProvider
    implements WorkshopBuildProvider {
  WorkshopLocalBuildProvider({
    required WorkshopLocalBuildConfiguration configuration,
  }) : _configuration = configuration;

  final WorkshopLocalBuildConfiguration _configuration;

  final Map<String, Process> _runningProcesses =
      <String, Process>{};

  final Set<String> _cancelledRequests =
      <String>{};

  @override
  WorkshopBuildExecutionMode get executionMode =>
      WorkshopBuildExecutionMode.offlineLocal;

  @override
  Future<WorkshopToolchainInfo> inspectToolchain(
    WorkshopBuildTarget target,
  ) async {
    if (!_targetCanRunHere(target)) {
      return WorkshopToolchainInfo(
        target: target,
        status: WorkshopToolchainStatus.unavailable,
        executionMode: executionMode,
        name: 'Flutter local toolchain',
        message:
            'The current platform cannot provide a local '
            '${target.name} Flutter build.',
      );
    }

    final executable =
        File(_configuration.flutterExecutable);

    if (!await executable.exists()) {
      return WorkshopToolchainInfo(
        target: target,
        status: WorkshopToolchainStatus.unavailable,
        executionMode: executionMode,
        name: 'Flutter local toolchain',
        path: _configuration.flutterExecutable,
        missingComponents: const <String>[
          'flutter_executable',
        ],
        message:
            'Flutter executable was not found at the configured path.',
      );
    }

    try {
      final result = await _capture(
        executable: executable.path,
        arguments: const ['--version', '--machine'],
        environment: _configuration.environment,
      );

      if (result.failureCode == 'local_process_timeout') {
        throw TimeoutException('Flutter toolchain inspection timed out.');
      }
      if (result.exitCode != 0) {
        return WorkshopToolchainInfo(
          target: target,
          status: WorkshopToolchainStatus.invalid,
          executionMode: executionMode,
          name: 'Flutter local toolchain',
          path: executable.path,
          message:
              'Flutter exists but could not be executed.',
        );
      }

      return WorkshopToolchainInfo(
        target: target,
        status: WorkshopToolchainStatus.available,
        executionMode: executionMode,
        name: 'Flutter local toolchain',
        version: _extractFlutterVersion(
          result.stdout.toString(),
        ),
        path: executable.path,
        message:
            'Flutter local toolchain is executable.',
      );
    } on TimeoutException {
      return WorkshopToolchainInfo(
        target: target,
        status: WorkshopToolchainStatus.invalid,
        executionMode: executionMode,
        name: 'Flutter local toolchain',
        path: executable.path,
        message:
            'Flutter toolchain inspection timed out.',
      );
    } catch (error) {
      return WorkshopToolchainInfo(
        target: target,
        status: WorkshopToolchainStatus.invalid,
        executionMode: executionMode,
        name: 'Flutter local toolchain',
        path: executable.path,
        message: error.toString(),
      );
    }
  }

  @override
  Future<WorkshopBuildResult> build(WorkshopBuildRequest request) async {
    try {
      return await _build(request);
    } finally {
      _cancelledRequests.remove(request.id);
    }
  }

  Future<WorkshopBuildResult> _build(
    WorkshopBuildRequest request,
  ) async {
    final startedAt = DateTime.now();

    if (!_targetCanRunHere(request.target)) {
      return _failure(
        request,
        startedAt,
        'Target ${request.target.name} is not supported '
        'by the current local environment.',
        'local_target_not_supported',
      );
    }

    final projectDirectory =
        Directory(request.projectPath);

    if (!await projectDirectory.exists()) {
      return _failure(
        request,
        startedAt,
        'Project directory does not exist: '
        '${request.projectPath}',
        'project_directory_missing',
      );
    }

    final toolchain =
        await inspectToolchain(request.target);

    if (!toolchain.isAvailable) {
      return _failure(
        request,
        startedAt,
        toolchain.message ??
            'Local Flutter toolchain is unavailable.',
        'local_toolchain_unavailable',
      );
    }

    if (_cancelledRequests.contains(request.id)) {
      return WorkshopBuildResult(
        requestId: request.id,
        target: request.target,
        status: WorkshopBuildStatus.cancelled,
        startedAt: startedAt,
        finishedAt: DateTime.now(),
        message:
            'Local build was cancelled before starting.',
      );
    }

    final steps = <_BuildStep>[
      if (request.cleanBuild)
        const _BuildStep(
          name: 'clean',
          arguments: <String>['clean'],
        ),
      const _BuildStep(
        name: 'pub_get_offline',
        arguments: <String>[
          'pub',
          'get',
          '--offline',
        ],
      ),
      if (request.runFormatter)
        const _BuildStep(
          name: 'format',
          tool: _BuildTool.dart,
          arguments: <String>[
            'format',
            '--output=none',
            '--set-exit-if-changed',
            '.',
          ],
        ),
      if (request.runAnalyzer)
        const _BuildStep(
          name: 'analyze',
          arguments: <String>[
            'analyze',
            '--no-pub',
          ],
        ),
      if (request.runTests)
        const _BuildStep(
          name: 'test',
          arguments: <String>[
            'test',
            '--no-pub',
          ],
        ),
      _BuildStep(
        name: 'build',
        arguments: <String>[
          'build',
          _buildTargetArgument(request.target),
          '--no-pub',
          ...request.arguments,
        ],
      ),
    ];

    final stdoutBuffer = _BoundedOutput(_configuration.maxOutputCharacters);
    final stderrBuffer = _BoundedOutput(_configuration.maxOutputCharacters);

    bool? formatPassed;
    bool? analysisPassed;
    bool? testsPassed;

    for (final step in steps) {
      if (_cancelledRequests.contains(request.id)) {
        return WorkshopBuildResult(
          requestId: request.id,
          target: request.target,
          status: WorkshopBuildStatus.cancelled,
          startedAt: startedAt,
          finishedAt: DateTime.now(),
          stdout: stdoutBuffer.toString(),
          stderr: stderrBuffer.toString(),
          message: 'Local build was cancelled.',
          formatPassed: formatPassed,
          analysisPassed: analysisPassed,
          testsPassed: testsPassed,
        );
      }

      stdoutBuffer.writeln(
        '[LOCAL_BUILD] request=${request.id} step=${step.name} '
        'tool=${step.tool.name} status=starting',
      );

      final result = await _runStep(
        request: request,
        step: step,
      );

      stdoutBuffer.write(result.stdout);
      stderrBuffer.write(result.stderr);
      stdoutBuffer.writeln(
        '[LOCAL_BUILD] request=${request.id} step=${step.name} '
        'status=completed exit_code=${result.exitCode}',
      );

      if (step.name == 'format') {
        formatPassed = result.exitCode == 0;
      }

      if (step.name == 'analyze') {
        analysisPassed = result.exitCode == 0;
      }

      if (step.name == 'test') {
        testsPassed = result.exitCode == 0;
      }

      if (_cancelledRequests.contains(request.id)) {
        return WorkshopBuildResult(
          requestId: request.id,
          target: request.target,
          status: WorkshopBuildStatus.cancelled,
          startedAt: startedAt,
          finishedAt: DateTime.now(),
          stdout: stdoutBuffer.toString(),
          stderr: stderrBuffer.toString(),
          message: 'Local build was cancelled.',
          formatPassed: formatPassed,
          analysisPassed: analysisPassed,
          testsPassed: testsPassed,
        );
      }

      if (result.exitCode != 0) {
        final environmentFailure = result.failureCode != null
            ? null
            : classifyLocalBuildEnvironmentFailure(
                step: step.name,
                output: '${result.stdout}\n${result.stderr}',
              );
        return WorkshopBuildResult(
          requestId: request.id,
          target: request.target,
          status: WorkshopBuildStatus.failed,
          startedAt: startedAt,
          finishedAt: DateTime.now(),
          stdout: stdoutBuffer.toString(),
          stderr: stderrBuffer.toString(),
          exitCode: result.exitCode,
          message: environmentFailure?.message ??
              'Local ${step.name} step failed.',
          errors: <String>[
            result.failureCode ??
                environmentFailure?.code ??
                'local_${step.name}_failed',
          ],
          formatPassed: formatPassed,
          analysisPassed: analysisPassed,
          testsPassed: testsPassed,
        );
      }
    }

    final artifactPath =
        await _findArtifact(
      request.projectPath,
      request.target,
    );

    return WorkshopBuildResult(
      requestId: request.id,
      target: request.target,
      status: WorkshopBuildStatus.succeeded,
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      artifactPath: artifactPath,
      stdout: stdoutBuffer.toString(),
      stderr: stderrBuffer.toString(),
      exitCode: 0,
      formatPassed: formatPassed,
      analysisPassed: analysisPassed,
      testsPassed: testsPassed,
      message: artifactPath == null
          ? 'Build completed but no artifact was detected.'
          : 'Local Flutter build completed successfully.',
      warnings: artifactPath == null
          ? const <String>[
              'build_artifact_not_detected',
            ]
          : const <String>[],
    );
  }

  @override
  Future<void> cancel(
    String requestId,
  ) async {
    _cancelledRequests.add(requestId);

    final process =
        _runningProcesses[requestId];

    if (process == null) {
      return;
    }

    _terminate(process);
  }

  Future<_ProcessResult> _runStep({
    required WorkshopBuildRequest request,
    required _BuildStep step,
  }) async {
    final environment = <String, String>{
      ...Platform.environment,
      ..._configuration.environment,
      ...request.environment,
    };

    final executable = step.tool == _BuildTool.dart
        ? _resolveDartExecutable()
        : _configuration.flutterExecutable;

    return _capture(
      executable: executable,
      arguments: step.arguments,
      workingDirectory: request.projectPath,
      environment: environment,
      requestId: request.id,
    );
  }

  /// Bound capture while bytes arrive, and enforce one deadline for exit AND
  /// pipe EOF. A descendant holding a pipe open must not hang the build.
  Future<_ProcessResult> _capture({
    required String executable,
    required List<String> arguments,
    required Map<String, String> environment,
    String? workingDirectory,
    String? requestId,
  }) async {
    final stdoutBuffer = _BoundedOutput(_configuration.maxOutputCharacters);
    final stderrBuffer = _BoundedOutput(_configuration.maxOutputCharacters);
    Process? process;
    StreamSubscription<String>? stdoutSubscription;
    StreamSubscription<String>? stderrSubscription;
    try {
      final child = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: Platform.isWindows,
      );
      process = child;
      if (requestId != null) {
        _runningProcesses[requestId] = child;
      }
      final out = child.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stdoutBuffer.write);
      stdoutSubscription = out;
      final err = child.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(stderrBuffer.write);
      stderrSubscription = err;
      var exitCode = -1;
      final completed = Future.wait<void>([
        out.asFuture<void>(),
        err.asFuture<void>(),
        child.exitCode.then<void>((code) { exitCode = code; }),
      ], eagerError: true);
      if (requestId != null && _cancelledRequests.contains(requestId)) {
        _terminate(child);
      }
      await completed.timeout(_configuration.timeout);
      return _ProcessResult(
        exitCode: exitCode,
        stdout: stdoutBuffer.toString(),
        stderr: stderrBuffer.toString(),
      );
    } on TimeoutException {
      if (process != null) _terminate(process);
      stderrBuffer.writeln('Local process timed out.');
      return _ProcessResult(
        exitCode: -1,
        stdout: stdoutBuffer.toString(),
        stderr: stderrBuffer.toString(),
        failureCode: 'local_process_timeout',
      );
    } catch (error) {
      if (process != null) _terminate(process);
      stderrBuffer.writeln(error.toString());
      return _ProcessResult(
        exitCode: -1,
        stdout: stdoutBuffer.toString(),
        stderr: stderrBuffer.toString(),
        failureCode: 'local_process_execution_failed',
      );
    } finally {
      await stdoutSubscription?.cancel();
      await stderrSubscription?.cancel();
      if (requestId != null) _runningProcesses.remove(requestId);
    }
  }

  void _terminate(Process process) {
    try {
      process.kill(Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill);
    } catch (_) {
      // The direct child might already have exited.
    }
  }

  String _resolveDartExecutable() {
    final configured = _configuration.dartExecutable?.trim();
    if (configured != null && configured.isNotEmpty) {
      return configured;
    }

    final flutterExecutable = _configuration.flutterExecutable.trim();
    final flutterFile = File(flutterExecutable);
    final hasExplicitPath = flutterFile.isAbsolute ||
        flutterExecutable.contains(Platform.pathSeparator);
    if (hasExplicitPath) {
      final siblingName = Platform.isWindows ? 'dart.bat' : 'dart';
      final sibling = File(
        '${flutterFile.parent.path}${Platform.pathSeparator}$siblingName',
      );
      if (sibling.existsSync()) {
        return sibling.path;
      }
    }

    return 'dart';
  }

  Future<String?> _findArtifact(
    String projectPath,
    WorkshopBuildTarget target,
  ) async {
    final candidates = <String>[];

    switch (target) {
      case WorkshopBuildTarget.android:
        candidates.addAll(<String>[
          '$projectPath/build/app/outputs/'
              'flutter-apk/app-release.apk',
          '$projectPath/build/app/outputs/'
              'flutter-apk/app-debug.apk',
        ]);

      case WorkshopBuildTarget.web:
        candidates.add(
          '$projectPath/build/web',
        );

      case WorkshopBuildTarget.windows:
        candidates.add(
          '$projectPath/build/windows/x64/runner/Release',
        );

      case WorkshopBuildTarget.linux:
        candidates.add(
          '$projectPath/build/linux/x64/release/bundle',
        );

      case WorkshopBuildTarget.macos:
        candidates.add(
          '$projectPath/build/macos/Build/Products/Release',
        );

      case WorkshopBuildTarget.ios:
        candidates.add(
          '$projectPath/build/ios/iphoneos/Runner.app',
        );
    }

    for (final candidate in candidates) {
      final type =
          FileSystemEntity.typeSync(candidate);

      if (type == FileSystemEntityType.file ||
          type == FileSystemEntityType.directory) {
        return candidate;
      }
    }

    return null;
  }

  String _buildTargetArgument(
    WorkshopBuildTarget target,
  ) {
    switch (target) {
      case WorkshopBuildTarget.android:
        return 'apk';

      case WorkshopBuildTarget.windows:
        return 'windows';

      case WorkshopBuildTarget.linux:
        return 'linux';

      case WorkshopBuildTarget.macos:
        return 'macos';

      case WorkshopBuildTarget.ios:
        return 'ios';

      case WorkshopBuildTarget.web:
        return 'web';
    }
  }

  bool _targetCanRunHere(
    WorkshopBuildTarget target,
  ) {
    switch (target) {
      case WorkshopBuildTarget.android:
        return true;

      case WorkshopBuildTarget.web:
        return true;

      case WorkshopBuildTarget.windows:
        return Platform.isWindows;

      case WorkshopBuildTarget.linux:
        return Platform.isLinux;

      case WorkshopBuildTarget.macos:
      case WorkshopBuildTarget.ios:
        return Platform.isMacOS;
    }
  }

  String? _extractFlutterVersion(
    String output,
  ) {
    final value = output.trim();

    if (value.isEmpty) {
      return null;
    }

    try {
      final decoded = jsonDecode(value);

      if (decoded is Map &&
          decoded['frameworkVersion'] is String) {
        return decoded['frameworkVersion']
            as String;
      }
    } catch (_) {
      // Fallback al testo normale.
    }

    return value
        .split(RegExp(r'\r?\n'))
        .first
        .trim();
  }

  WorkshopBuildResult _failure(
    WorkshopBuildRequest request,
    DateTime startedAt,
    String message,
    String errorCode,
  ) {
    return WorkshopBuildResult(
      requestId: request.id,
      target: request.target,
      status: WorkshopBuildStatus.failed,
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      message: message,
      errors: <String>[
        errorCode,
      ],
    );
  }

  Future<void> dispose() async {
    for (final process
        in _runningProcesses.values) {
      try {
        process.kill();
      } catch (_) {}
    }

    _runningProcesses.clear();
    _cancelledRequests.clear();
  }
}

enum _BuildTool {
  flutter,
  dart,
}

final class _BuildStep {
  const _BuildStep({
    required this.name,
    required this.arguments,
    this.tool = _BuildTool.flutter,
  });

  final String name;
  final List<String> arguments;
  final _BuildTool tool;
}

final class _ProcessResult {
  const _ProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.failureCode,
  });

  final String? failureCode;
  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Keeps initial context and the most recent diagnostics with bounded storage.
/// FIFO chunks avoid rebuilding a full log for every incoming line.
final class _BoundedOutput {
  _BoundedOutput(this.limit);

  final int limit;
  final StringBuffer _head = StringBuffer();
  final Queue<String> _tail = Queue<String>();
  int _tailLength = 0;
  int _omitted = 0;

  void writeln(String value) => write('$value\n');

  void write(String value) {
    if (value.isEmpty) return;
    final headSpace = limit ~/ 4 - _head.length;
    if (headSpace > 0) {
      final take = value.length < headSpace ? value.length : headSpace;
      _head.write(value.substring(0, take));
      value = value.substring(take);
    }
    if (value.isEmpty) return;
    final tailLimit = limit - limit ~/ 4;
    if (value.length >= tailLimit) {
      _omitted += _tailLength + value.length - tailLimit;
      _tail.clear();
      _tail.add(value.substring(value.length - tailLimit));
      _tailLength = tailLimit;
      return;
    }
    _tail.add(value);
    _tailLength += value.length;
    while (_tailLength > tailLimit) {
      final first = _tail.removeFirst();
      final excess = _tailLength - tailLimit;
      final drop = first.length < excess ? first.length : excess;
      _tailLength -= drop;
      _omitted += drop;
      if (drop < first.length) _tail.addFirst(first.substring(drop));
    }
  }

  @override
  String toString() =>
      '${_head.toString()}${_omitted == 0 ? '' : '\n[... $_omitted output characters omitted ...]\n'}${_tail.join()}';
}
