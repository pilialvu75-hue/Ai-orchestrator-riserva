import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_llama_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

// Fixed diagnostic dispositions only. Never log child stderr, raw output,
// path, command or exception details, even when classifying a failure.
enum _DiagnosticDisposition {
  accepted,
  shutdownUnconfirmed,
  suppressedAfterUnconfirmedShutdown,
  invalidSystemRoot,
  executableUnavailable,
  setupOrSpawnFailed,
  childNonzero,
  werQueryFailed,
  werNoMatchingRecord,
  werParseFailed,
  oversized,
  empty,
  invalidEncoding,
  invalidPayload,
  deadline,
  collectionFailed,
}

typedef _DiagnosticCapture = ({
  _DiagnosticDisposition disposition,
  String? output,
});

_DiagnosticCapture _finishDiagnostic(int exitCode, bool oversized, List<int> bytes,
    {bool wer = false}) {
  if (exitCode != 0) {
    final disposition = !wer ? _DiagnosticDisposition.childNonzero : switch (exitCode) {
      11 => _DiagnosticDisposition.werQueryFailed,
      12 => _DiagnosticDisposition.werParseFailed,
      13 => _DiagnosticDisposition.werNoMatchingRecord,
      _ => _DiagnosticDisposition.childNonzero,
    };
    return (disposition: disposition, output: null);
  }
  if (oversized) {
    return (disposition: _DiagnosticDisposition.oversized, output: null);
  }
  try {
    final value = ascii.decode(bytes).trim();
    if (value.isEmpty) {
      return (disposition: _DiagnosticDisposition.empty, output: null);
    }
    return (disposition: _DiagnosticDisposition.accepted, output: value);
  } on FormatException {
    return (disposition: _DiagnosticDisposition.invalidEncoding, output: null);
  }
}

const _hashFailures = <String>{
  'invalidPath', 'rootNotDirectory', 'reparsePoint', 'ancestorNotDirectory',
  'notRegular', 'tooLarge', 'pathUnavailable', 'hashFailed', 'invalidDigest',
};

Map<String, String>? _parseHashDiagnostic(String output, Set<String> allowed) {
  if (output.length > 1400 || output.isEmpty) return null;
  final accepted = <String, String>{};
  for (final line in output.split(RegExp(r'\r?\n'))) {
    final match = RegExp(r'^([a-z0-9.-]{1,40})=([a-zA-Z0-9]{1,64})$').firstMatch(line);
    if (match == null || !allowed.contains(match[1]) || accepted.containsKey(match[1])) return null;
    final value = match[2]!;
    if (!_hashFailures.contains(value) && !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) return null;
    accepted[match[1]!] = value;
  }
  return accepted;
}

class _BundledProvider extends LocalRuntimeProvider {
  _BundledProvider(this.helper, ResourceMonitor resources)
      : super(windowsResources: resources);
  final String helper;
  String? _lastResolved;
  DateTime? _lastStarted;
  int? _lastPid;
  List<String> _lastSafeFlags = const [];
  bool _diagnosticShutdownUnconfirmed = false;

  void resetFailureCapture() {
    _lastResolved = null;
    _lastStarted = null;
    _lastPid = null;
    _lastSafeFlags = const [];
  }

  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) async {
    final resolved = WindowsLlamaRuntime.resolveExecutable(
      appExecutable: File(helper).parent.path + r'\ai_orchestrator.exe',
      environment: {
        'LLAMA_CPP_EXECUTABLE': r'C:\missing\old-workaround.exe',
        if (Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1')
          'AI_ORCHESTRATOR_WINDOWS_MODERN_RUNTIME': '1',
      },
      windowsVersion: Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1' ? 'Windows 11 10.0' : 'Windows 7 6.1',
    );
    if (Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1') {
      expect(resolved, contains(r'\runtime-modern\'));
    }
    _lastResolved = resolved;
    _lastStarted = DateTime.now().toUtc();
    _lastPid = null;
    _lastSafeFlags = _safeNumericFlags(arguments);
    // Preserve the actual process, invocation, environment, cwd and streams.
    final process = await Process.start(resolved, arguments, workingDirectory: Directory.systemTemp.path);
    _lastPid = process.pid;
    return process;
  }

  // Failure-only, best effort; never print paths, arbitrary argv, stdout,
  // stderr, event XML/messages or diagnostic exception text.
  Future<void> captureFailure(String? model) async {
    // Never collect host event data or model hashes on a user's machine.
    if (Platform.environment['GITHUB_ACTIONS'] != 'true' ||
        Platform.environment['RUNNER_OS'] != 'Windows') return;
    final resolved = _lastResolved;
    final start = _lastStarted;
    final pid = _lastPid;
    if (resolved == null || start == null) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] process_identity=unavailable');
      return;
    }
    final workspace = Platform.environment['GITHUB_WORKSPACE'];
    final runnerTemp = Platform.environment['RUNNER_TEMP'];
    if (workspace == null || runnerTemp == null ||
        !_localDrivePath(workspace) || !_localDrivePath(runnerTemp)) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] process_identity=unavailable');
      return;
    }
    final root = p.windows.join(workspace, 'build', 'windows', 'x64', 'runner', 'Release');
    if (p.windows.normalize(File(helper).parent.path) != p.windows.normalize(root)) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] process_identity=unexpected');
      return;
    }
    final legacy = p.windows.normalize(p.windows.join(root, 'llama-completion.exe'));
    final modern = p.windows.normalize(p.windows.join(root, 'runtime-modern', 'llama-completion.exe'));
    final selected = p.windows.normalize(resolved);
    if (selected != legacy && selected != modern) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] process_identity=unexpected');
      return;
    }
    final logical = selected == modern
        ? 'runtime-modern/llama-completion.exe' : 'legacy/llama-completion.exe';
    stdout.writeln('[WINDOWS_SMOKE_DIAG] executable=$logical flags=${_lastSafeFlags.join(",")}');
    // Capture an already-recorded application event before hashing. No wait
    // for a future event and no dumps, elevation or event log configuration.
    if (pid != null) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] wer=${await _existingCrashEvent(pid, start)}');
    } else {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] wer=unavailable');
    }
    final expectedModel = p.windows.join(runnerTemp, 'windows-gguf-smoke', 'stories15M-q8_0.gguf');
    final fixtureMatches = model != null &&
        p.windows.normalize(model) == p.windows.normalize(expectedModel);
    final hashes = await _boundedHashes(modern: selected == modern, fixtureMatches: fixtureMatches);
    for (final hash in hashes) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] sha256 $hash');
    }
  }

  // Exact finite required files from the pinned b11753 bundle script.
  // Optional backend DLLs are intentionally not enumerated or named.
  static const _modernFiles = {
    'llama-completion.exe', 'llama-completion-impl.dll', 'llama-server.exe',
    'llama-server-impl.dll', 'mtmd.dll', 'llama-common.dll', 'llama.dll',
    'ggml.dll', 'ggml-base.dll', 'ggml-cpu-x64.dll', 'libomp.dll',
  };
  static const _werModules = {
    'ntdll.dll', 'kernelbase.dll', 'kernel32.dll', 'ucrtbase.dll',
    'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll',
    ..._modernFiles, 'other-module',
  };

  static List<String> _safeNumericFlags(List<String> args) {
    const allowed = {'-n', '--temp', '--top-p', '--top-k', '--repeat-penalty',
      '-c', '-t', '-ngl', '--verbosity'};
    const fixed = {'--no-conversation', '--simple-io', '--no-display-prompt'};
    final result = <String>[];
    // Only inspect positions in the fixed argument structure. Skip the
    // user/model values following -m/-p even if they look like a flag.
    for (var i = 0; i < args.length && result.length < 20; i++) {
      final flag = args[i];
      if (flag == '-m' || flag == '-p') { i++; continue; }
      if (fixed.contains(flag)) {
        result.add(flag);
      } else if (flag == '--color' && i+1 < args.length && args[i+1] == 'off') {
        result.add('--color=off'); i++;
      } else if (allowed.contains(flag) && i+1 < args.length) {
        final value = args[++i];
        if (RegExp(r'^-?[0-9]{1,6}(?:\.[0-9]{1,8})?$').hasMatch(value)) {
          result.add('$flag=$value');
        }
      }
    }
    return result;
  }

  static bool _localDrivePath(String path) => RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

  Future<List<String>> _boundedHashes(
      {required bool modern, required bool fixtureMatches}) async {
    // All paths are derived inside a bounded child from the fixed CI roots.
    // Hash only regular local files with no reparse point anywhere in their
    // path. Kill the child on deadline, rather than leave an async Dart file
    // stream reading after its Future times out.
    final command = '\$modern=${modern ? r'$true' : r'$false'}; '
        '\$fixture=${fixtureMatches ? r'$true' : r'$false'}; ' + r'''
        $ErrorActionPreference = 'Stop'
        function SafeFile([string]$path) {
          try {
            $full = [IO.Path]::GetFullPath($path)
            if ($full -notmatch '^[A-Za-z]:\\') { return 'invalidPath' }
            $cursor = [IO.Path]::GetPathRoot($full)
            $parts = $full.Substring($cursor.Length).Split([char]'\')
            if ($parts.Length -lt 1 -or $parts.Length -gt 32) { return 'invalidPath' }
            $rootItem = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if ($rootItem -isnot [IO.DirectoryInfo]) { return 'rootNotDirectory' }
            if (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'reparsePoint' }
            for ($i=0; $i -lt $parts.Length; $i++) {
              if (!$parts[$i] -or $parts[$i] -in @('.','..')) { return 'invalidPath' }
              $cursor = Join-Path $cursor $parts[$i]
              $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
              if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'reparsePoint' }
              if ($i -lt $parts.Length-1) {
                if ($item -isnot [IO.DirectoryInfo]) { return 'ancestorNotDirectory' }
              } else {
                if ($item -isnot [IO.FileInfo]) { return 'notRegular' }
                if ($item.Length -gt 536870912) { return 'tooLarge' }
              }
            }
            return 'accepted'
          } catch { return 'pathUnavailable' }
        }
        function EmitHash([string]$label,[string]$path) {
          $disposition = SafeFile $path
          if ($disposition -ne 'accepted') {
            [Console]::WriteLine(('{0}={1}' -f $label,$disposition))
            return
          }
          try {
            $digest = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
            if ($digest -match '^[a-f0-9]{64}$') {
              [Console]::WriteLine(('{0}={1}' -f $label,$digest))
            } else {
              [Console]::WriteLine(('{0}=invalidDigest' -f $label))
            }
          } catch { [Console]::WriteLine(('{0}=hashFailed' -f $label)) }
        }
        try {
          $root = Join-Path $env:GITHUB_WORKSPACE 'build\windows\x64\runner\Release'
          if ($modern) {
            $root = Join-Path $root 'runtime-modern'
            foreach ($name in @('llama-completion.exe','llama-completion-impl.dll','llama-server.exe','llama-server-impl.dll','mtmd.dll','llama-common.dll','llama.dll','ggml.dll','ggml-base.dll','ggml-cpu-x64.dll','libomp.dll')) {
              EmitHash $name (Join-Path $root $name)
            }
          } else {
            EmitHash 'llama-completion.exe' (Join-Path $root 'llama-completion.exe')
          }
          if ($fixture) {
            EmitHash 'fixture.gguf' (Join-Path $env:RUNNER_TEMP 'windows-gguf-smoke\stories15M-q8_0.gguf')
          }
          exit 0
        } catch { exit 1 }
      ''';
    final capture = await _runDiagnostic(command, maxBytes: 1400, seconds: 8);
    final output = capture.output;
    if (output == null) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=sha256 outcome=${capture.disposition.name}');
      return const ['unavailable'];
    }
    final allowed = modern ? <String>{..._modernFiles} : {'llama-completion.exe'};
    if (fixtureMatches) allowed.add('fixture.gguf');
    final parsed = _parseHashDiagnostic(output, allowed);
    if (parsed == null) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=sha256 outcome=${_DiagnosticDisposition.invalidPayload.name}');
      return const ['unavailable'];
    }
    final accepted = <String>[];
    stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=sha256 outcome=accepted');
    for (final entry in parsed.entries) {
      if (_hashFailures.contains(entry.value)) {
        stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=sha256 label=${entry.key} outcome=${entry.value}');
        accepted.add('${entry.key}=unavailable');
      } else {
        accepted.add('${entry.key}=${entry.value}');
      }
    }
    for (final missing in allowed.difference(parsed.keys.toSet())) {
      accepted.add('$missing=unavailable');
    }
    return accepted;
  }

  Future<String> _existingCrashEvent(int pid, DateTime start) async {
    try {
      if (pid <= 0) return 'unavailable';
      final endMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final startMs = start.millisecondsSinceEpoch;
      // PowerShell receives only integer PID and Unix times. Never pass the
      // resolved file path, model path, argv, or a potentially private value.
      final command = '\$targetPid=$pid; \$startMs=$startMs; \$endMs=$endMs; ' + r'''
        $ErrorActionPreference = 'Stop'
        $start = [DateTimeOffset]::FromUnixTimeMilliseconds($startMs).LocalDateTime
        $end = [DateTimeOffset]::FromUnixTimeMilliseconds($endMs).LocalDateTime
        try {
          $events = Get-WinEvent -FilterHashtable @{LogName='Application';Id=1000;StartTime=$start;EndTime=$end} -MaxEvents 64 -ErrorAction Stop
        } catch { exit 11 }
        try {
          foreach ($event in $events) {
            if ($event.ProviderName -ne 'Application Error' -or $event.Id -ne 1000) { continue }
            [xml]$xml = $event.ToXml()
            $fields = @{}
            foreach ($data in $xml.Event.EventData.Data) {
              if ($data.Name -in @('AppName','ModuleName','ExceptionCode','ProcessId')) {
                $fields[$data.Name] = [string]$data.'#text'
              }
            }
            if ($fields.AppName -ne 'llama-completion.exe') { continue }
            $rawPid = $fields.ProcessId
            if ($rawPid -match '^0x[0-9a-fA-F]{1,8}$') {
              $eventPid = [Convert]::ToUInt32($rawPid.Substring(2),16)
            } elseif ($rawPid -match '^[0-9]{1,10}$') {
              $eventPid = [uint64]$rawPid
            } else { continue }
            if ($eventPid -ne $targetPid) { continue }
            $code = $fields.ExceptionCode
            if ($code -notmatch '^(?:0x)?[0-9a-fA-F]{8}$') { continue }
            $code = $code -replace '^0x',''
            $module = $fields.ModuleName
            if ($module -notin @('ntdll.dll','kernelbase.dll','kernel32.dll','ucrtbase.dll','vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','llama-completion.exe','llama-completion-impl.dll','llama-server.exe','llama-server-impl.dll','mtmd.dll','llama-common.dll','llama.dll','ggml.dll','ggml-base.dll','ggml-cpu-x64.dll','libomp.dll')) {
              $module = 'other-module'
            }
            [Console]::WriteLine(('event=1000 module=' + $module.ToLowerInvariant() + ' exception=' + $code.ToLowerInvariant()))
            exit 0
          }
        } catch { exit 12 }
        exit 13
      ''';
      final capture = await _runDiagnostic(command, maxBytes: 192, seconds: 4, wer: true);
      final output = capture.output;
      if (output == null) {
        stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=wer outcome=${capture.disposition.name}');
        return 'unavailable';
      }
      final match = RegExp(r'^event=1000 module=([a-z0-9.-]{1,40}) exception=([a-f0-9]{8})$')
          .firstMatch(output);
      if (match == null || !_werModules.contains(match[1])) {
        stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=wer outcome=${_DiagnosticDisposition.invalidPayload.name}');
        return 'unavailable';
      }
      stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=wer outcome=accepted');
      return output;
    } catch (_) {
      stdout.writeln('[WINDOWS_SMOKE_DIAG] disposition phase=wer outcome=${_DiagnosticDisposition.collectionFailed.name}');
      return 'unavailable';
    }
  }

  Future<_DiagnosticCapture> _runDiagnostic(String command,
      {required int maxBytes, required int seconds, bool wer = false}) async {
    if (_diagnosticShutdownUnconfirmed) {
      return (disposition: _DiagnosticDisposition.suppressedAfterUnconfirmedShutdown, output: null);
    }
    Process? lookup;
    try {
      final systemRoot = Platform.environment['SystemRoot'];
      if (systemRoot == null || !_localDrivePath(systemRoot)) {
        return (disposition: _DiagnosticDisposition.invalidSystemRoot, output: null);
      }
      final powershell = p.windows.join(systemRoot, 'System32', 'WindowsPowerShell',
          'v1.0', 'powershell.exe');
      if (!File(powershell).existsSync()) {
        return (disposition: _DiagnosticDisposition.executableUnavailable, output: null);
      }
      lookup = await Process.start(powershell,
          ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', command]);
      final bytes = <int>[];
      var oversized = false;
      final output = lookup.stdout.forEach((chunk) {
        if (oversized || bytes.length + chunk.length > maxBytes) { oversized = true; return; }
        bytes.addAll(chunk);
      });
      final errors = lookup.stderr.drain<void>();
      final exitFuture = lookup.exitCode;
      await Future.wait<void>([output, errors, exitFuture.then<void>((_) {})])
          .timeout(Duration(seconds: seconds));
      return _finishDiagnostic(await exitFuture, oversized, bytes, wer: wer);
    } catch (error) {
      // No new file stream in the Dart test. Stop the diagnostic process on
      // any failure or timeout. Never print captured errors or partial data.
      if (lookup != null) {
        try { lookup.kill(); } catch (_) {}
        try {
          await lookup.exitCode.timeout(const Duration(seconds: 1));
        } catch (_) {
          _diagnosticShutdownUnconfirmed = true;
        }
      }
      final disposition = _diagnosticShutdownUnconfirmed
          ? _DiagnosticDisposition.shutdownUnconfirmed
          : error is TimeoutException
              ? _DiagnosticDisposition.deadline
              : lookup == null
                  ? _DiagnosticDisposition.setupOrSpawnFailed
                  : _DiagnosticDisposition.collectionFailed;
      return (disposition: disposition, output: null);
    }
  }
}

void main() {
  test('diagnostic result dispositions never release rejected output', () {
    final cases = <(int, bool, List<int>, _DiagnosticDisposition)>[
      (1, false, ascii.encode('ignored'), _DiagnosticDisposition.childNonzero),
      (0, true, ascii.encode('ignored'), _DiagnosticDisposition.oversized),
      (0, false, const [], _DiagnosticDisposition.empty),
      (0, false, ascii.encode('  \r\n'), _DiagnosticDisposition.empty),
      (0, false, const [255], _DiagnosticDisposition.invalidEncoding),
    ];
    for (final (code, oversized, bytes, expected) in cases) {
      final result = _finishDiagnostic(code, oversized, bytes);
      expect(result.disposition, expected);
      expect(result.output, isNull);
    }
    final accepted = _finishDiagnostic(0, false, ascii.encode('ok\r\n'));
    expect(accepted.disposition, _DiagnosticDisposition.accepted);
    expect(accepted.output, 'ok');
  });
  test('WER fixed exit-stage codes do not release child output', () {
    final cases = <(int, _DiagnosticDisposition)>[
      (11, _DiagnosticDisposition.werQueryFailed),
      (12, _DiagnosticDisposition.werParseFailed),
      (13, _DiagnosticDisposition.werNoMatchingRecord),
      (14, _DiagnosticDisposition.childNonzero),
    ];
    for (final (code, expected) in cases) {
      final result = _finishDiagnostic(code, false, ascii.encode('ignored'), wer: true);
      expect(result.disposition, expected);
      expect(result.output, isNull);
      expect(_finishDiagnostic(code, false, const []).disposition,
          _DiagnosticDisposition.childNonzero);
    }
  });
  test('hash parser permits only fixed labels, digests and finite failure dispositions', () {
    const allowed = {'llama-completion.exe', 'fixture.gguf'};
    final hash = List.filled(64, 'a').join();
    expect(_parseHashDiagnostic('llama-completion.exe=$hash\nfixture.gguf=reparsePoint', allowed),
        {'llama-completion.exe': hash, 'fixture.gguf': 'reparsePoint'});
    for (final failure in _hashFailures) {
      expect(_parseHashDiagnostic('fixture.gguf=$failure', allowed), {'fixture.gguf': failure});
    }
    for (final invalid in [
      '', 'fixture.gguf=unknownReason', 'other.dll=$hash',
      'fixture.gguf=pathUnavailable\nfixture.gguf=$hash',
      'fixture.gguf=C:\\private', 'fixture.gguf=${List.filled(1400, 'a').join()}',
      'fixture.gguf=$hash\nraw output',
    ]) {
      expect(_parseHashDiagnostic(invalid, allowed), isNull);
    }
  });
  final helper = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER'];
  final model = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL'];
  test('bundled Windows provider generates real GGUF text repeatedly', () async {
    // Native engine is real; the Flutter test runner has no resource MethodChannel.
    // Supply deterministic admission telemetry, not a purported hardware reading.
    final resources = ResourceMonitor(sampler: () async => <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 * 1073741824,
      'availableBytes': 8 * 1073741824, 'windowsCommitAvailableBytes': 8 * 1073741824,
    }, logger: (_) {});
    addTearDown(resources.dispose);
    final provider = _BundledProvider(helper!, resources);
    for (var turn = 0; turn < 2; turn++) {
      provider.resetFailureCapture();
      try {
        final responses = await provider.streamInference(
          request: InferenceRequest(
            sessionId: 'bundle-smoke-$turn', prompt: 'Once upon a time',
            modelId: 'tinyllama', modelPath: model, maxTokens: 8, temperature: 0,
          ),
          cancellationToken: CancellationToken(),
        ).toList();
        expect(responses.last.isFinal, isTrue);
        expect(responses.last.isError, isFalse, reason: responses.last.errorMessage);
        expect(responses.last.text.trim(), isNotEmpty);
        expect(responses.last.text, isNot(contains('[end of text]')));
        expect(provider.isRuntimeVerified(modelPath: model), isTrue);
      } catch (_) {
        // Preserve the original test exception/stack and mandatory gate.
        try { await provider.captureFailure(model); } catch (_) {
          // Diagnostic errors must not replace the original failing assertion.
        }
        rethrow;
      }
    }
  }, skip: !Platform.isWindows || helper == null || model == null,
     timeout: const Timeout(Duration(minutes: 3)));
}
