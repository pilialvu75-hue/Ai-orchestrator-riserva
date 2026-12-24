import 'dart:io';
import 'package:ai_orchestrator/core/system/background_download.dart';
import 'package:ai_orchestrator/core/voice/kokoro_assets.dart';
import 'package:ai_orchestrator/core/voice/stt_asset_inspection.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/storage/runtime_model_path_resolver.dart';
import 'package:ai_orchestrator/features/settings/model_management/model_runtime_manifest.dart';

enum ModelFileIntegrityStatus {
  unknown,
  presentPublicStorage,
  presentInternalStorage,
  // File is present but below the minimum acceptable size threshold (< 85% of
  // expected).  This indicates a previously interrupted or truncated download.
  incomplete,
  missing,
  corrupted,
  interrupted,
  failed,
}

class ModelFileInspection {
  const ModelFileInspection({
    required this.spec,
    required this.status,
    required this.path,
    this.actualBytes,
    this.message,
  });

  final RuntimeModelFileSpec spec;
  final ModelFileIntegrityStatus status;
  final String path;
  final int? actualBytes;
  final String? message;
}

class ModelDownloadInterruptedException implements Exception {
  const ModelDownloadInterruptedException(this.message);

  final String message;
}

class ModelDownloadFailureException implements Exception {
  const ModelDownloadFailureException(this.message);

  final String message;
}

class ModelManagementService {
  ModelManagementService({
    Dio? dio,
    RuntimeModelPathResolver? pathResolver,
    VoiceModelDownloader? voiceModelDownloader,
    required LocalAiRepository localAiRepository,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 30),
                receiveTimeout: const Duration(hours: 2),
                sendTimeout: const Duration(seconds: 30),
                headers: const <String, dynamic>{},
              ),
            ),
       _localAiRepository = localAiRepository,
       _pathResolver = pathResolver ?? const RuntimeModelPathResolver(),
       _voiceModelDownloader = voiceModelDownloader;

  final Dio _dio;
  final LocalAiRepository _localAiRepository;
  final RuntimeModelPathResolver _pathResolver;
  final VoiceModelDownloader? _voiceModelDownloader;

  // Minimum acceptable fraction of expectedBytes for a file to be considered
  // present and usable.  Files below this threshold are treated as incomplete
  // (interrupted download).  This mirrors the same constant used by
  // VoiceModelDownloader so both pipelines apply identical acceptance criteria.
  static const double _minAcceptableFraction = 0.70;

  Future<List<ModelFileInspection>> inspectAll() async {
    final inspections = <ModelFileInspection>[];
    for (final spec in ModelRuntimeManifest.files) {
      inspections.add(await inspect(spec));
    }
    return inspections;
  }

  Future<ModelFileInspection> inspect(RuntimeModelFileSpec spec) async {
    if (spec.section == ModelManagementSection.voiceTtsItalian) {
      final paths = await KokoroAssets.verifiedPaths();
      return ModelFileInspection(
        spec: spec,
        status: paths == null ? ModelFileIntegrityStatus.missing
            : ModelFileIntegrityStatus.presentInternalStorage,
        path: paths?['model'] ?? (await KokoroAssets.directory()).path,
        message: paths == null ? 'Scarica o ripara il pacchetto Kokoro.' : 'Pacchetto Kokoro verificato.',
      );
    }
    if (spec.section == ModelManagementSection.voiceStt) {
      final assets = await SttAssetInspection.resolve(_pathResolver);
      final hasCorrupt = assets.problems.values.contains(SttAssetProblem.compressedArchive);
      final hasUnreadable = assets.problems.values.contains(SttAssetProblem.unreadable);
      final status = assets.complete
          ? (assets.publicStorage ? ModelFileIntegrityStatus.presentPublicStorage
              : ModelFileIntegrityStatus.presentInternalStorage)
          : hasUnreadable ? ModelFileIntegrityStatus.failed
          : hasCorrupt ? ModelFileIntegrityStatus.corrupted
          : assets.anyPresent ? ModelFileIntegrityStatus.incomplete
          : ModelFileIntegrityStatus.missing;
      return ModelFileInspection(
        spec: spec,
        status: status,
        path: assets.files[spec.fileName]?.path ?? '',
        actualBytes: assets.bytes.isEmpty ? null : assets.bytes.values.fold<int>(0, (a, b) => a + b),
        message: assets.complete
            ? 'Quattro file STT presenti; avvia il riconoscitore per la verifica operativa.'
            : 'Pacchetto STT non disponibile: ${assets.details}.',
      );
    }
    final resolution = await _resolveFile(spec);
    final file = resolution.file;
    final fullPath = file.path;
    try {
      if (!resolution.exists) {
        return ModelFileInspection(
          spec: spec,
          status: ModelFileIntegrityStatus.missing,
          path: fullPath,
        );
      }
      final fileLength = await file.length();
      if (fileLength <= 0) {
        return ModelFileInspection(
          spec: spec,
          status: ModelFileIntegrityStatus.missing,
          path: fullPath,
          actualBytes: fileLength,
          message: 'File vuoto (0 byte rilevati)',
        );
      }
      final minBytes = (spec.expectedBytes * _minAcceptableFraction).toInt();
      if (fileLength < minBytes) {
        return ModelFileInspection(
          spec: spec,
          status: ModelFileIntegrityStatus.incomplete,
          path: fullPath,
          actualBytes: fileLength,
          message:
              'Download incompleto: ${_formatBytes(fileLength)} rilevati, '
              'attesi almeno ${_formatBytes(minBytes)} '
              '(${_formatBytes(spec.expectedBytes)} stimati)',
        );
      }
      return ModelFileInspection(
        spec: spec,
        status: resolution.location == RuntimeModelStorageLocation.publicDownload
            ? ModelFileIntegrityStatus.presentPublicStorage
            : ModelFileIntegrityStatus.presentInternalStorage,
        path: fullPath,
        actualBytes: fileLength,
      );
    } catch (error) {
      return ModelFileInspection(
        spec: spec,
        status: ModelFileIntegrityStatus.failed,
        path: fullPath,
        message: 'Errore verifica: $error',
      );
    }
  }

  final Map<String, Future<ModelFileInspection>> _downloads = {};

  Future<ModelFileInspection> forceDownload(
    RuntimeModelFileSpec spec, {
    required void Function(double progress) onProgress,
  }) {
    final existing = _downloads[spec.id];
    if (existing != null) return existing;
    final operation = _forceDownload(spec, onProgress: onProgress)
        .whenComplete(() { _downloads.remove(spec.id); });
    _downloads[spec.id] = operation;
    return operation;
  }

  Future<ModelFileInspection> _forceDownload(
    RuntimeModelFileSpec spec, {
    required void Function(double progress) onProgress,
  }) async {
    if (spec.section == ModelManagementSection.voiceTtsItalian) {
      await KokoroAssets.install(onProgress);
      return inspect(spec);
    }
    if (spec.section == ModelManagementSection.voiceStt) {
      // Nemotron download is a tar.bz2 bundle, NEVER a raw encoder.onnx.
      // The dedicated pipeline extracts/validates all four members before install.
      final downloader = _voiceModelDownloader ?? VoiceModelDownloader(
        dio: _dio, pathResolver: _pathResolver,
      );
      await downloader.downloadSttModels(onProgress: onProgress);
      return inspect(spec);
    }
    final destination = await _resolvePrivateFile(spec);
    final destinationDir = destination.parent;
    if (!await destinationDir.exists()) {
      await destinationDir.create(recursive: true);
    }

    final tempFile = File('${destination.path}.part');
    if (await tempFile.exists()) {
      _log('[FORCE_DL_TEMP_CLEANUP] removing stale temp file: ${tempFile.path}');
      await tempFile.delete();
    }

    _log(
      '[FORCE_DL_BEGIN] file=${spec.fileName} '
      'url=${spec.downloadUrl} '
      'expectedBytes=${spec.expectedBytes} '
      'dest=${destination.path}',
    );

    try {
      int? serverContentLength;

      if (Platform.isAndroid) {
        await BackgroundDownload.transfer(
          url: spec.downloadUrl, title: spec.fileName, destination: tempFile,
          onProgress: (received, total) {
            if (total > 0) serverContentLength = total;
            final denominator = total > 0 ? total : spec.expectedBytes;
            onProgress(denominator > 0
                ? (received / denominator).clamp(0.0, 1.0).toDouble() : 0.0);
          },
        );
      } else {
      await _dio.download(
        spec.downloadUrl,
        tempFile.path,
        deleteOnError: true,
        options: Options(
          headers: const <String, dynamic>{},
          followRedirects: true,
          maxRedirects: 10,
        ),
        onReceiveProgress: (received, total) {
          if (total > 0 && serverContentLength == null) {
            serverContentLength = total;
            _log(
              '[FORCE_DL_CONTENT_LENGTH] file=${spec.fileName} '
              'content-length=$total expectedBytes=${spec.expectedBytes}',
            );
          }
          final denominator = total > 0 ? total : spec.expectedBytes;
          final progress = (received / denominator).clamp(0.0, 1.0).toDouble();
          onProgress(progress);
        },
      );

      }

      final length = await tempFile.length();
      _log(
        '[FORCE_DL_DOWNLOADED] file=${spec.fileName} '
        'savedBytes=$length '
        'serverContentLength=${serverContentLength ?? "unknown"} '
        'expectedBytes=${spec.expectedBytes}',
      );

      final minBytes = (spec.expectedBytes * _minAcceptableFraction).toInt();
      if (length <= 0) {
        await _safeDeleteFile(tempFile, '[FORCE_DL_REJECT_EMPTY]');
        throw ModelDownloadFailureException(
          'File vuoto dopo download: ${spec.fileName}',
        );
      }
      if (length < minBytes) {
        await _safeDeleteFile(tempFile, '[FORCE_DL_REJECT_INCOMPLETE]');
        throw ModelDownloadFailureException(
          'Download incompleto: ${_formatBytes(length)} ricevuti, '
          'attesi almeno ${_formatBytes(minBytes)} '
          '(${_formatBytes(spec.expectedBytes)} stimati) — ${spec.fileName}',
        );
      }

      if (await destination.exists()) {
        await destination.delete();
      }
      _log(
        '[FORCE_DL_RENAME] temp=${tempFile.path} -> dest=${destination.path}',
      );
      await tempFile.rename(destination.path);
      _log('[FORCE_DL_RENAME_OK] file=${spec.fileName}');
      if (Platform.isAndroid) await BackgroundDownload.release(spec.downloadUrl);

      onProgress(1.0);
      final inspection = await inspect(spec);
      _log(
        '[FORCE_DL_COMPLETE] file=${spec.fileName} '
        'status=${inspection.status} '
        'actualBytes=${inspection.actualBytes ?? "unknown"}',
      );
      return inspection;
    } on DioException catch (error) {
      await _safeDeleteFile(tempFile, '[FORCE_DL_DIO_ERROR_CLEANUP]');
      _log(
        '[FORCE_DL_FAIL] file=${spec.fileName} '
        'dioType=${error.type} '
        'statusCode=${error.response?.statusCode ?? "N/A"} '
        'message=${error.message}',
      );
      if (_isInterruption(error)) {
        throw const ModelDownloadInterruptedException(
          'Download interrotto - Clicca per riprovare',
        );
      }
      throw ModelDownloadFailureException(
        'Download fallito (${error.response?.statusCode ?? "N/A"}): ${error.message}',
      );
    } catch (error) {
      if (Platform.isAndroid && error is ModelDownloadFailureException) {
        await BackgroundDownload.release(spec.downloadUrl);
      }
      await _safeDeleteFile(tempFile, '[FORCE_DL_ERROR_CLEANUP]');
      _log('[FORCE_DL_FAIL] file=${spec.fileName} error=$error');
      if (error is ModelDownloadInterruptedException ||
          error is ModelDownloadFailureException) {
        rethrow;
      }
      throw ModelDownloadFailureException('Errore download: $error');
    }
  }

  Future<void> exportAllRuntimeModels({
    required void Function(double progress) onProgress,
    String? destinationDirectory,
  }) async {
    late final Directory publicDir;

    if (Platform.isAndroid) {
      final hasPermission = await _checkAndRequestStoragePermissions();
      if (!hasPermission) {
        throw const ModelDownloadFailureException(
          'Permessi storage negati. Abilita l’accesso ai file e riprova.',
        );
      }
      publicDir = await _pathResolver.ensurePublicModelsDirectory();
    } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final selected = destinationDirectory?.trim();
      if (selected == null || selected.isEmpty) {
        throw const ModelDownloadFailureException(
          'Seleziona una cartella di destinazione per il backup.',
        );
      }
      publicDir = Directory(
        p.join(selected, 'AiOrchestrator', 'models'),
      );
      if (!await publicDir.exists()) {
        await publicDir.create(recursive: true);
      }
    } else {
      throw const ModelDownloadFailureException(
        'Esportazione modelli non supportata su questa piattaforma.',
      );
    }
    final copyJobs = <_ExportCopyJob>[];
    final seenDestinations = <String>{};

    for (final spec in ModelRuntimeManifest.files) {
      if (spec.section == ModelManagementSection.voiceTtsItalian) {
        final kokoro = await KokoroAssets.directory();
        if (await kokoro.exists()) {
          await for (final file in kokoro.list(recursive: true, followLinks: false)) {
            if (file is! File) continue;
            final destination = File(p.join(publicDir.path, KokoroAssets.directoryName,
                p.relative(file.path, from: kokoro.path)));
            if (seenDestinations.add(destination.path)) {
              copyJobs.add(_ExportCopyJob(source: file, destination: destination));
            }
          }
        }
        continue;
      }
      final source = await _resolvePrivateFile(spec);
      if (!await source.exists()) continue;
      final destination = File(p.join(publicDir.path, spec.fileName));
      if (!seenDestinations.add(destination.path)) continue;
      copyJobs.add(
        _ExportCopyJob(
          source: source,
          destination: destination,
        ),
      );
    }

    final llmSource = await _resolveLlmFileToExport();
    if (llmSource != null) {
      final fileName = p.basename(llmSource.path);
      final destination = File(p.join(publicDir.path, fileName));
      if (seenDestinations.add(destination.path)) {
        copyJobs.add(
          _ExportCopyJob(
            source: llmSource,
            destination: destination,
          ),
        );
      }
    }

    if (copyJobs.isEmpty) {
      onProgress(1.0);
      return;
    }

    onProgress(0.0);
    for (var index = 0; index < copyJobs.length; index++) {
      final job = copyJobs[index];
      await _copyFileWithProgress(
        source: job.source,
        destination: job.destination,
        onProgress: (fileProgress) {
          final aggregate = (index + fileProgress) / copyJobs.length;
          onProgress(aggregate.clamp(0.0, 1.0).toDouble());
        },
      );
      onProgress(((index + 1) / copyJobs.length).clamp(0.0, 1.0).toDouble());
    }
  }

  bool _isInterruption(DioException error) {
    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.cancel ||
        error.type == DioExceptionType.unknown;
  }

  Future<RuntimeModelResolution> _resolveFile(RuntimeModelFileSpec spec) {
    return _pathResolver.resolveForRead(
      fileName: spec.fileName,
      privateRelativeDirectory: spec.relativeDirectory,
    );
  }

  Future<File> _resolvePrivateFile(RuntimeModelFileSpec spec) {
    return _pathResolver.privateFileByName(
      spec.fileName,
      relativeDirectory: spec.relativeDirectory,
    );
  }

  Future<bool> _checkAndRequestStoragePermissions() async {
    if (!Platform.isAndroid) return true;
    if (await Permission.manageExternalStorage.isGranted ||
        await Permission.storage.isGranted) {
      return true;
    }
    final manageStatus = await Permission.manageExternalStorage.request();
    if (manageStatus.isGranted) return true;
    final storageStatus = await Permission.storage.request();
    return storageStatus.isGranted;
  }

  Future<File?> _resolveLlmFileToExport() async {
    final selected = await _localAiRepository.getSelectedModel();
    String? selectedPath;
    selected.fold(
      (_) {},
      (model) {
        selectedPath = model?.localPath;
      },
    );

    if (selectedPath != null && selectedPath!.trim().isNotEmpty) {
      final selectedFileName = p.basename(selectedPath!.trim());
      final resolution = await _pathResolver.resolveForRead(
        fileName: selectedFileName,
        privateAbsolutePathHint: selectedPath!.trim(),
      );
      if (resolution.exists) {
        return resolution.file;
      }
    }

    final privateDir = await _pathResolver.privateModelsDirectory();
    if (!await privateDir.exists()) {
      return null;
    }
    try {
      await for (final entity in privateDir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.toLowerCase().endsWith('.gguf')) continue;
        if (await entity.exists()) return entity;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _copyFileWithProgress({
    required File source,
    required File destination,
    required void Function(double progress) onProgress,
  }) async {
    if (source.path == destination.path) {
      onProgress(1.0);
      return;
    }
    final parent = destination.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final totalBytes = await source.length();
    if (totalBytes <= 0) {
      await source.copy(destination.path);
      onProgress(1.0);
      return;
    }
    final sink = destination.openWrite();
    var copiedBytes = 0;
    try {
      await for (final chunk in source.openRead()) {
        sink.add(chunk);
        copiedBytes += chunk.length;
        onProgress((copiedBytes / totalBytes).clamp(0.0, 1.0).toDouble());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    onProgress(1.0);
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0B';
    const kb = 1024;
    const mb = kb * 1024;
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)}MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(1)}KB';
    }
    return '${bytes}B';
  }

  // Deletes a file if it exists, logging the action with the provided tag.
  // Deletion failures are logged but not rethrown: a failed cleanup is not
  // a fatal error (the partial file may be re-deleted on next attempt), and
  // the original download exception must propagate unmodified to the caller.
  Future<void> _safeDeleteFile(File file, String logTag) async {
    if (await file.exists()) {
      _log('$logTag path=${file.path}');
      try {
        await file.delete();
      } catch (deleteError) {
        _log('$logTag DELETE_WARN unable to delete file: $deleteError');
      }
    }
  }

  static void _log(String message) => stderr.writeln('[MODEL_MGMT] $message');
}

class _ExportCopyJob {
  const _ExportCopyJob({
    required this.source,
    required this.destination,
  });

  final File source;
  final File destination;
}

