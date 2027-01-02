import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/core/system/background_download.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/error/exceptions.dart';
import 'package:ai_orchestrator/core/storage/runtime_model_path_resolver.dart';
import 'package:ai_orchestrator/core/runtime/inference/qwen3_vl_reference.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/bundled_model_registry_service.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/download_integrity.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/reference_asset_verifier.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';

/// Magic bytes that every valid GGUF file starts with: ASCII "GGUF".
const List<int> _ggufMagic = [0x47, 0x47, 0x55, 0x46];

const String _filePickerPlatformExceptionCode = 'FilePicker';

class _ModelFileValidationResult {
  const _ModelFileValidationResult(this.status, {this.message});

  final ModelValidationStatus status;
  final String? message;
}

/// Low-level service that handles model file I/O and downloads.
///
/// Downloading is resumable:
///
///   .part missing
///        ↓
///   normal HTTP download
///
///   .part exists
///        ↓
///   HTTP Range: bytes=<existing>-
///        ↓
///   206 → append
///   200 → server ignored Range → restart safely from zero
///
/// A failed network transfer never promotes the .part file to the final
/// GGUF path. The partial file is deliberately preserved so that the next
/// attempt can continue from the already downloaded bytes.
///
/// The same service also supports exporting downloaded GGUF models to the
/// public runtime-model directory used by the existing Voice/Model Management
/// infrastructure.
class ModelDownloadService {
  ModelDownloadService({
    Dio? dio,
    FilePicker? filePicker,
    BundledModelRegistryService? bundledModelRegistryService,
  })  : _dio = dio ?? _buildDownloadDio(),
        _filePicker = filePicker ?? FilePicker.platform,
        _bundledModelRegistryService =
            bundledModelRegistryService ??
                const BundledModelRegistryService();

  /// Builds a Dio instance explicitly configured for public unauthenticated
  /// model downloads.
  static Dio _buildDownloadDio() {
    return Dio(
      BaseOptions(
        headers: const <String, dynamic>{},
        followRedirects: true,
        maxRedirects: 10,
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: AppConstants.modelDownloadTimeout,
        sendTimeout: const Duration(seconds: 30),
      ),
    );
  }

  final Dio _dio;
  final FilePicker _filePicker;
  final BundledModelRegistryService _bundledModelRegistryService;

  final RuntimeModelPathResolver _pathResolver =
      const RuntimeModelPathResolver();

  final Map<String, CancelToken> _cancelTokens = {};
  Future<AiModel>? _referenceDownloadOperation;
  // Keep the exact pinned SHA/stat gate, but never hash multi-GB GGUF bytes
  // in the UI isolate or duplicate verification of the same file stamp.
  final ReferenceAssetVerifier _referenceVerifier = ReferenceAssetVerifier();

  static const Uuid _uuid = Uuid();

  static const MethodChannel _androidChannel =
      MethodChannel('com.aiorchestrator/android_intents');

  static const int _maxDownloadAttempts = 3;

  // ── Model list helpers ─────────────────────────────────────────────────────

  /// Builds the list of [AiModel] objects, checking local storage for each one.
  ///
  /// Built-in models are loaded from the shared manifest through
  /// [BundledModelRegistryService]. Custom and imported models are merged into
  /// the same list.
  Future<List<AiModel>> getAvailableModels() async {
    final modelsDir = await _modelsDirectory();

    final catalog = await _bundledModelRegistryService.loadCatalog();

    final builtIn = await Future.wait(
      catalog.map((entry) => _resolveBundledModel(entry, modelsDir)),
    );

    final custom = await loadCustomModelEntries();
    final imported = await loadImportedModelEntries();

    final verifiedCustom = await Future.wait(
      custom.map(_refreshStoredModel),
    );

    final verifiedImported = await Future.wait(
      imported.map(_refreshStoredModel),
    );

    return <AiModel>[
      ...builtIn,
      ...verifiedCustom,
      ...verifiedImported,
    ];
  }

  /// Resolve only the requested model. Selection is a hot path for startup
  /// and inference; validating unrelated catalogue entries can stream multi-GB
  /// reference assets before a single selected model is returned. Preserve the
  /// full catalogue's precedence and the exact per-entry validation.
  Future<AiModel?> getModelById(String modelId) async {
    final catalog = await _bundledModelRegistryService.loadCatalog();
    final builtIn = catalog.where((m) => m['id'] == modelId).firstOrNull;
    if (builtIn != null) {
      return _resolveBundledModel(builtIn, await _modelsDirectory());
    }

    final custom = await loadCustomModelEntries();
    final customModel = custom.where((m) => m.id == modelId).firstOrNull;
    if (customModel != null) {
      return _refreshStoredModel(customModel);
    }

    final imported = await loadImportedModelEntries();
    final importedModel = imported.where((m) => m.id == modelId).firstOrNull;
    if (importedModel != null) {
      return _refreshStoredModel(importedModel);
    }

    return null;
  }

  Future<AiModel> _resolveBundledModel(
    Map<String, dynamic> m,
    Directory modelsDir,
  ) async {
    final fileName = m['fileName'] as String;
    final file = File('${modelsDir.path}/$fileName');

    final resolution = await _pathResolver.resolveForRead(
      fileName: fileName,
      privateAbsolutePathHint: file.path,
    );

    final downloaded = resolution.exists;
    final effectiveFile = resolution.file;

    ModelValidationStatus status;

    if (downloaded) {
      status = isClearlyTruncatedModel(
              await effectiveFile.length(), m['sizeBytes'] as int)
          ? ModelValidationStatus.invalidModel
          : await _validateModelFile(effectiveFile);
    } else {
      status = ModelValidationStatus.notDownloaded;
    }

    if (status == ModelValidationStatus.validatedOk &&
        m['id'] == Qwen3VlReference.modelId) {
      final companion = await _pathResolver.resolveForRead(
        fileName: Qwen3VlReference.projector.fileName,
        privateAbsolutePathHint: p.join(modelsDir.path, Qwen3VlReference.projector.fileName),
      );
      if (!await _matchesReferenceAsset(effectiveFile, Qwen3VlReference.model)) {
        status = ModelValidationStatus.invalidModel;
      } else if (!companion.exists) {
        status = ModelValidationStatus.notDownloaded;
      } else {
        status = await _matchesReferenceAsset(companion.file, Qwen3VlReference.projector)
            ? await _validateModelFile(companion.file)
            : ModelValidationStatus.invalidModel;
      }
    }

    return AiModel(
      id: m['id'] as String,
      displayName: m['displayName'] as String,
      fileName: fileName,
      downloadUrl: m['downloadUrl'] as String,
      version: m['version'] as String,
      sizeBytes: m['sizeBytes'] as int,
      sizeCategory: m['sizeCategory'] as String? ??
          _inferSizeCategory(
            fileName: fileName,
            sizeBytes: m['sizeBytes'] as int,
            runtimeModelId: m['id'] as String,
          ),
      description: m['description'] as String,
      isDownloaded: status == ModelValidationStatus.validatedOk,
      localPath: downloaded ? effectiveFile.path : null,
      platformTarget: m['platformTarget'] as String?,
      validationStatus: status,
    );
  }

  // ── Download ───────────────────────────────────────────────────────────────

  /// Downloads [model] using resumable `.part` storage.
  ///
  /// The partial file survives network failures, process interruption and
  /// cancellation. A final GGUF is published only after validation succeeds.
  Future<AiModel> downloadModel(
    AiModel model, {
    void Function(double progress)? onProgress,
  }) async {
    final uri = Uri.tryParse(model.downloadUrl);

    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw DownloadException(
        'Invalid download URL for ${model.id}: "${model.downloadUrl}"',
      );
    }

    if (model.id == Qwen3VlReference.modelId) {
      if (model.fileName != Qwen3VlReference.model.fileName ||
          model.downloadUrl != Qwen3VlReference.model.downloadUrl ||
          model.sizeBytes != Qwen3VlReference.model.sizeBytes) {
        throw const DownloadException('Unexpected Qwen3-VL reference artifact.');
      }
      return _downloadReferencePair(model, onProgress);
    }
    _rejectStandaloneReferenceAsset(model.fileName, uri);
    final modelsDir = await _modelsDirectory();
    final filePath = '${modelsDir.path}/${model.fileName}';
    final result = await _downloadResumable(
      modelId: model.id, url: model.downloadUrl, filePath: filePath,
      expectedBytes: model.sizeBytes, onProgress: onProgress,
    );
    return _downloadedModel(model, result);
  }

  AiModel _downloadedModel(AiModel model, _DownloadResult result) =>
      model.copyWith(
        isDownloaded: true,
        localPath: result.path,
        validationStatus: result.status,
        sizeCategory: _inferSizeCategory(
          fileName: model.fileName,
          sizeBytes: result.sizeBytes,
          runtimeModelId: model.runtimeModelId ?? model.id,
        ),
      );

  static void _rejectStandaloneReferenceAsset(String name, Uri uri) {
    final remoteName = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    if (Qwen3VlReference.isProjectorName(name) ||
        Qwen3VlReference.isProjectorName(remoteName) ||
        Qwen3VlReference.assetForName(name) != null ||
        Qwen3VlReference.assetForName(remoteName) != null) {
      throw const DownloadException(
        'Use the paired Qwen3-VL catalogue entry; a projector is not a standalone language model.',
      );
    }
  }

  // One cancellation lease and one operation cover both assets, including
  // directory lookup, digest verification and the boundary between transfers.
  Future<AiModel> _downloadReferencePair(
    AiModel model, void Function(double)? onProgress,
  ) {
    final existing = _referenceDownloadOperation;
    if (existing != null) return existing;
    final token = CancelToken();
    _cancelTokens[model.id] = token;
    final operation = _runReferencePair(model, token, onProgress).whenComplete(() {
      if (identical(_cancelTokens[model.id], token)) _cancelTokens.remove(model.id);
      _referenceDownloadOperation = null;
    });
    _referenceDownloadOperation = operation;
    return operation;
  }

  Future<AiModel> _runReferencePair(
    AiModel model, CancelToken token, void Function(double)? onProgress,
  ) async {
    void checkActive() {
      if (token.isCancelled) {
        throw const DownloadException('Qwen3-VL paired download cancelled.');
      }
    }
    final modelsDir = await _modelsDirectory();
    const fraction = 2497282560 / Qwen3VlReference.totalBytes;
    final result = await Qwen3VlReference.downloadPair<_DownloadResult>(
      checkActive: checkActive,
      download: (asset) => _downloadResumable(
        modelId: model.id, url: asset.downloadUrl,
        filePath: p.join(modelsDir.path, asset.fileName),
        expectedBytes: asset.sizeBytes, sharedCancellation: token,
        onProgress: (value) {
          if (token.isCancelled) return;
          final progress = identical(asset, Qwen3VlReference.model)
              ? value * fraction : fraction + value * (1 - fraction);
          // 100% is reserved for successful verification of both assets.
          onProgress?.call(progress.clamp(0.0, 0.999).toDouble());
        },
      ),
    );
    checkActive();
    onProgress?.call(1.0);
    checkActive();
    return _downloadedModel(model, result);
  }

  /// Cancels an in-progress download.
  ///
  /// The `.part` file is intentionally preserved so that the next attempt
  /// can resume from the existing byte count.
  void cancelDownload(String modelId) {
    _cancelTokens[modelId]?.cancel('User cancelled');
    _cancelTokens.remove(modelId);
  }

  // ── Custom URL download ────────────────────────────────────────────────────

  Future<AiModel> downloadModelFromUrl(
    String url, {
    required String modelId,
    required String displayName,
    required String fileName,
    void Function(double progress)? onProgress,
  }) async {
    final uri = Uri.tryParse(url);

    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw DownloadException(
        'Invalid download URL for $modelId: "$url"',
      );
    }

    _rejectStandaloneReferenceAsset(fileName, uri);
    if (modelId == Qwen3VlReference.modelId) {
      throw const DownloadException('Use the paired Qwen3-VL catalogue entry.');
    }
    final modelsDir = await _modelsDirectory();
    final filePath = '${modelsDir.path}/$fileName';

    final result = await _downloadResumable(
      modelId: modelId,
      url: url,
      filePath: filePath,
      expectedBytes: 0,
      onProgress: onProgress,
    );

    final model = AiModel(
      id: modelId,
      displayName: displayName,
      fileName: fileName,
      downloadUrl: url,
      version: '1.0.0',
      sizeBytes: result.sizeBytes,
      description: 'Custom model from $url',
      isDownloaded: true,
      localPath: result.path,
      platformTarget: 'all',
      validationStatus: result.status,
      sizeCategory: _inferSizeCategory(
        fileName: fileName,
        sizeBytes: result.sizeBytes,
        runtimeModelId: modelId,
      ),
      source: 'custom_url',
    );

    await saveCustomModelEntry(model);

    return model;
  }

  // ── Resumable transfer implementation ─────────────────────────────────────

  final Map<String, Future<_DownloadResult>> _backgroundOperations = {};

  Future<_DownloadResult> _downloadResumable({
    required String modelId,
    required String url,
    required String filePath,
    required int expectedBytes,
    void Function(double progress)? onProgress,
    CancelToken? sharedCancellation,
  }) {
    final existing = _backgroundOperations[filePath];
    if (existing != null) return existing;
    final operation = _runDownloadResumable(modelId: modelId, url: url,
        filePath: filePath, expectedBytes: expectedBytes, onProgress: onProgress,
        sharedCancellation: sharedCancellation)
        .whenComplete(() { _backgroundOperations.remove(filePath); });
    _backgroundOperations[filePath] = operation;
    return operation;
  }

  Future<_DownloadResult> _runDownloadResumable({
    required String modelId,
    required String url,
    required String filePath,
    required int expectedBytes,
    void Function(double progress)? onProgress,
    CancelToken? sharedCancellation,
  }) async {
    final finalFile = File(filePath);
    final partFile = File('$filePath.part');
    final referenceAsset = Qwen3VlReference.assetForName(p.basename(filePath));

    final cancelToken = sharedCancellation ?? CancelToken();
    if (sharedCancellation == null) _cancelTokens[modelId] = cancelToken;

    try {
      for (var attempt = 1; attempt <= _maxDownloadAttempts; attempt++) {
        try {
          if (cancelToken.isCancelled) throw cancelToken.cancelError!;
          if (await finalFile.exists()) {
            final existingLength = await finalFile.length();

            if (existingLength > 0) {
              final validation = await _validateModelFileDetailed(
                finalFile,
                treatMissingAsMissing: false,
              );

              if (validation.status ==
                      ModelValidationStatus.validatedOk &&
                  !isClearlyTruncatedModel(existingLength, expectedBytes)) {
                if (cancelToken.isCancelled) throw cancelToken.cancelError!;
                return _DownloadResult(
                  path: finalFile.path,
                  sizeBytes: existingLength,
                  status: validation.status,
                );
              }
            }
            // Recover an old prematurely published file as resumable bytes.
            if (referenceAsset == null && !await partFile.exists()) {
              await finalFile.rename(partFile.path);
            }
          }
          // A complete but corrupt pinned partial cannot be resumed. Only
          // discard app-owned temporary bytes; retain valid incomplete parts.
          if (referenceAsset != null && await partFile.exists() &&
              await partFile.length() >= referenceAsset.sizeBytes &&
              !await _matchesReferenceAsset(partFile, referenceAsset)) {
            await partFile.delete();
          }

          if (cancelToken.isCancelled) throw cancelToken.cancelError!;
          if (Platform.isAndroid) {
            try {
            await BackgroundDownload.transfer(
              url: url,
              title: 'Modello $modelId',
              destination: partFile,
              cancelToken: cancelToken,
              onProgress: (received, total) => onProgress?.call(
                total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0.0,
              ),
            );
            } on StateError catch (error) {
              // A system cancellation/failure requires another explicit tap.
              throw DownloadException(error.message.toString());
            }
            final length = await partFile.length();
            final validation = await _validateModelFileDetailed(
              partFile, treatMissingAsMissing: false,
            );
            if (validation.status != ModelValidationStatus.validatedOk ||
                isClearlyTruncatedModel(length, expectedBytes)) {
              await BackgroundDownload.release(url);
              throw DownloadException('Downloaded model failed validation.');
            }
            if (cancelToken.isCancelled) throw cancelToken.cancelError!;
            if (await finalFile.exists()) await finalFile.delete();
            await partFile.rename(finalFile.path);
            await BackgroundDownload.release(url);
            onProgress?.call(1.0);
            return _DownloadResult(path: finalFile.path, sizeBytes: length,
                status: validation.status);
          }

          var existingBytes = 0;

          if (await partFile.exists()) {
            existingBytes = await partFile.length();

            // A valid magic header and a percentage cannot prove completion.
            // Ask the server to resume, even if the partial file looks large.
          }

          if (existingBytes > 0) {
            onProgress?.call(
              _initialProgress(
                existingBytes: existingBytes,
                expectedBytes: expectedBytes,
              ),
            );
          }

          final headers = <String, dynamic>{
            'Accept': '*/*',
            'Accept-Encoding': 'identity',
          };

          if (existingBytes > 0) {
            headers['Range'] = 'bytes=$existingBytes-';
          }

          final response = await _dio.get<ResponseBody>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: headers,
              followRedirects: true,
              maxRedirects: 10,
              validateStatus: (status) {
                return status != null &&
                    ((status >= 200 && status < 300) || status == 416);
              },
            ),
          );

          final statusCode = response.statusCode ?? 0;

          // A 416 can mean the .part already contains the complete object.
          // Validate it before promoting it.
          if (statusCode == 416 && existingBytes > 0) {
            var remoteSize = int.tryParse(RegExp(r'^bytes\s+\*/(\d+)$',
                    caseSensitive: false)
                .firstMatch(response.headers.value('content-range') ?? '')
                ?.group(1) ?? '');
            // Some CDNs omit Content-Range on an unsatisfiable EOF request.
            // Establish an exact HTTP total, never a catalogue estimate.
            if (remoteSize == null) {
              await response.data?.stream.listen((_) {}).cancel();
              remoteSize = await _probeRemoteTotal(url, cancelToken);
            }
            final validation = await _validateModelFileDetailed(
              partFile,
              treatMissingAsMissing: false,
            );

            if (validation.status ==
                    ModelValidationStatus.validatedOk &&
                remoteSize != null && remoteSize == existingBytes) {
              if (cancelToken.isCancelled) throw cancelToken.cancelError!;
              if (await finalFile.exists()) {
                await finalFile.delete();
              }

              await partFile.rename(finalFile.path);

              final finalLength = await finalFile.length();

              onProgress?.call(1.0);

              return _DownloadResult(
                path: finalFile.path,
                sizeBytes: finalLength,
                status: validation.status,
              );
            }

            throw DownloadException(
              'Server rejected resume for $modelId (HTTP 416) '
              'and exact completion could not be verified; partial file preserved.',
            );
          }

          if (response.data == null) {
            throw DownloadException(
              'Empty download response for $modelId.',
            );
          }

          final contentRange =
              response.headers.value('content-range');

          final contentLengthHeader =
              response.headers.value('content-length');

          final contentLength =
              int.tryParse(contentLengthHeader ?? '');

          final rangeStart = _parseRangeStart(contentRange);
          final rangeTotal = _parseRangeTotal(contentRange);

          var append = existingBytes > 0 && statusCode == 206;

          // Some servers ignore Range and answer 200. Never append a full
          // object to an existing partial file in that situation.
          if (existingBytes > 0 && statusCode == 200) {
            append = false;
            existingBytes = 0;
          }

          // If the server returned 206 but starts at a different offset,
          // refuse to append potentially duplicated/corrupt bytes.
          if (statusCode == 206 &&
              (rangeStart == null || rangeStart != existingBytes ||
                  rangeTotal == null)) {
            throw DownloadException('Invalid resume range for $modelId.');
          }

          final totalBytes = rangeTotal ??
              (append && contentLength != null
                  ? existingBytes + contentLength
                  : contentLength ?? expectedBytes);

          final sink = partFile.openWrite(
            mode: append ? FileMode.append : FileMode.write,
          );

          var receivedBytes = 0;

          try {
            await for (final chunk in response.data!.stream) {
              if (cancelToken.isCancelled) {
                throw DioException(
                  requestOptions: RequestOptions(path: url),
                  type: DioExceptionType.cancel,
                  message: 'Download cancelled.',
                );
              }

              sink.add(chunk);
              receivedBytes += chunk.length;

              final downloadedBytes =
                  existingBytes + receivedBytes;

              if (totalBytes > 0) {
                onProgress?.call(
                  (downloadedBytes / totalBytes)
                      .clamp(0.0, 1.0)
                      .toDouble(),
                );
              } else if (expectedBytes > 0) {
                onProgress?.call(
                  (downloadedBytes / expectedBytes)
                      .clamp(0.0, 1.0)
                      .toDouble(),
                );
              }
            }

            await sink.flush();
          } finally {
            await sink.close();
          }

          final savedLength = await partFile.length();

          if (savedLength <= 0) {
            throw DownloadException(
              'Downloaded file is empty for $modelId.',
            );
          }

          final exactTotal = rangeTotal ?? contentLength;
          if (!hasCompleteDownload(
            savedBytes: savedLength,
            receivedBytes: receivedBytes,
            remoteTotal: exactTotal,
            responseLength: contentLength,
          )) {
            throw DownloadException(
              'Download incomplete for $modelId: $savedLength bytes saved; '
              'remote total: $exactTotal. Retry to resume.',
            );
          }

          final validation = await _validateModelFileDetailed(
            partFile,
            treatMissingAsMissing: false,
          );

          if (validation.status !=
              ModelValidationStatus.validatedOk) {
            throw DownloadException(
              validation.message ??
                  'Downloaded file is not a valid GGUF for $modelId.',
            );
          }

          if (cancelToken.isCancelled) throw cancelToken.cancelError!;
          if (await finalFile.exists()) {
            await finalFile.delete();
          }

          await partFile.rename(finalFile.path);

          final finalLength = await finalFile.length();

          onProgress?.call(1.0);

          return _DownloadResult(
            path: finalFile.path,
            sizeBytes: finalLength,
            status: validation.status,
          );
        } on DioException catch (error) {
          if (CancelToken.isCancel(error) ||
              error.type == DioExceptionType.cancel) {
            throw DownloadException(
              'Download cancelled for $modelId',
            );
          }

          final isTransient =
              _isTransientDownloadError(error);

          if (!isTransient || attempt == _maxDownloadAttempts) {
            final statusCode =
                error.response?.statusCode;

            final responseBody =
                error.response?.data?.toString() ??
                    '<no body>';

            stderr.writeln(
              '[ModelDownloadService] Download failed for '
              '$modelId: HTTP $statusCode – $responseBody',
            );

            rethrow;
          }

          stderr.writeln(
            '[ModelDownloadService] transient download error '
            'for $modelId; preserving .part and retrying '
            '(attempt $attempt/$_maxDownloadAttempts): '
            '${error.message}',
          );

          await Future<void>.delayed(
            Duration(seconds: attempt * 2),
          );
        } on DownloadException {
          rethrow;
        } catch (error) {
          if (attempt == _maxDownloadAttempts) {
            throw DownloadException(
              'Download failed for $modelId: $error',
            );
          }

          stderr.writeln(
            '[ModelDownloadService] unexpected download error '
            'for $modelId; preserving .part and retrying '
            '(attempt $attempt/$_maxDownloadAttempts): $error',
          );

          await Future<void>.delayed(
            Duration(seconds: attempt * 2),
          );
        }
      }

      throw DownloadException(
        'Download failed for $modelId after '
        '$_maxDownloadAttempts attempts.',
      );
    } finally {
      if (sharedCancellation == null &&
          identical(_cancelTokens[modelId], cancelToken)) {
        _cancelTokens.remove(modelId);
      }
    }
  }

  /// Probe only exact HTTP range metadata; never use the catalogue estimate.
  /// Cancel immediately if the server ignores Range and starts a full body.
  Future<int?> _probeRemoteTotal(String url, CancelToken cancelToken) async {
    final response = await _dio.get<ResponseBody>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        headers: const {
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
          'Range': 'bytes=0-0',
        },
        followRedirects: true,
        maxRedirects: 10,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 500,
      ),
    );
    try {
      if (response.statusCode != 206) return null;
      final match = RegExp(r'^bytes\s+0-0/(\d+)$', caseSensitive: false)
          .firstMatch(response.headers.value('content-range')?.trim() ?? '');
      final total = int.tryParse(match?.group(1) ?? '');
      return total != null && total > 0 ? total : null;
    } finally {
      await response.data?.stream.listen((_) {}).cancel();
    }
  }

  bool _isTransientDownloadError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.transformTimeout:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badCertificate:
      case DioExceptionType.badResponse:
      case DioExceptionType.cancel:
        return false;
    }
  }

  double _initialProgress({
    required int existingBytes,
    required int expectedBytes,
  }) {
    if (existingBytes <= 0) return 0.0;

    if (expectedBytes > 0) {
      return (existingBytes / expectedBytes)
          .clamp(0.0, 0.99)
          .toDouble();
    }

    return 0.0;
  }

  int? _parseRangeStart(String? contentRange) {
    if (contentRange == null ||
        contentRange.trim().isEmpty) {
      return null;
    }

    final match = RegExp(
      r'bytes\s+(\d+)-(\d+)/',
      caseSensitive: false,
    ).firstMatch(contentRange);

    if (match == null) {
      return null;
    }

    return int.tryParse(match.group(1)!);
  }

  int? _parseRangeTotal(String? contentRange) {
    if (contentRange == null ||
        contentRange.trim().isEmpty) {
      return null;
    }

    final match = RegExp(
      r'bytes\s+\d+-\d+/(\d+)',
      caseSensitive: false,
    ).firstMatch(contentRange);

    if (match == null) {
      return null;
    }

    return int.tryParse(match.group(1)!);
  }

  // ── GGUF import ────────────────────────────────────────────────────────────

  Future<AiModel?> importLocalModel({
    String? existingModelId,
  }) async {
    final result = await _pickGgufFileWithFallback();

    if (result == null || result.files.isEmpty) {
      return null;
    }

    final picked = result.files.single;

    final rawPath = picked.path?.trim();

    if (rawPath == null || rawPath.isEmpty) {
      throw const DownloadException(
        'Selected file is not accessible from the picker.',
      );
    }

    if (Qwen3VlReference.isProjectorName(picked.name) ||
        Qwen3VlReference.isProjectorName(p.basename(rawPath))) {
      throw const DownloadException('A multimodal projector is not a standalone language model.');
    }

    final validation = await _validateModelPath(
      rawPath,
      treatMissingAsMissing: true,
    );

    if (validation.status !=
        ModelValidationStatus.validatedOk) {
      throw DownloadException(
        validation.message ??
            'Selected file is invalid.',
      );
    }

    final resolvedPath = await _normalizePath(rawPath);
    final file = File(resolvedPath);

    final sizeBytes = await file.length();

    final fileName = picked.name.trim().isNotEmpty
        ? picked.name.trim()
        : p.basename(resolvedPath);

    if (Qwen3VlReference.assetForName(fileName) == Qwen3VlReference.model &&
        !await _matchesReferenceAsset(file, Qwen3VlReference.model)) {
      throw const DownloadException('Qwen3-VL reference SHA-256 or size mismatch.');
    }
    final family = _inferModelFamily(fileName);

    final runtimeModelId = _inferRuntimeModelId(
      fileName: fileName,
      sizeBytes: sizeBytes,
      family: family,
    );

    final identifier =
        await _persistAndroidDocumentUri(
      picked.identifier,
    );

    final fingerprint = _buildModelFingerprint(
      path: resolvedPath,
      identifier: identifier,
    );

    final current =
        await loadImportedModelEntries();

    final existing = existingModelId == null
        ? null
        : current
            .where(
              (model) => model.id == existingModelId,
            )
            .firstOrNull;

    final duplicate = current
        .where(
          (model) =>
              _buildModelFingerprint(
                path: model.localPath,
                identifier: model.externalUri,
              ) ==
              fingerprint,
        )
        .firstOrNull;

    final modelId = existingModelId ??
        duplicate?.id ??
        'local_import_${_uuid.v5(
          Namespace.url.value,
          fingerprint,
        )}';

    final model = AiModel(
      id: modelId,
      displayName: existing?.displayName ??
          _buildImportedDisplayName(
            fileName,
            family,
          ),
      fileName: fileName,
      downloadUrl: '',
      version: 'local',
      sizeBytes: sizeBytes,
      description: _buildImportedDescription(
        fileName,
        family,
      ),
      isDownloaded: true,
      localPath: resolvedPath,
      platformTarget:
          _inferPlatformTarget(runtimeModelId),
      validationStatus:
          ModelValidationStatus.validatedOk,
      source: 'local_import',
      importedAt:
          existing?.importedAt ?? DateTime.now(),
      externalUri: identifier,
      runtimeModelId: runtimeModelId,
      detectedFamily: family,
      // Filename tier is a display claim only. The existing GGUF header
      // validation does not establish parameter count or architecture.
      sizeCategory: _claimedQwen3SmallTier(fileName, runtimeModelId)
          ? '0.6B'
          : _inferSizeCategory(
              fileName: fileName,
              sizeBytes: sizeBytes,
              runtimeModelId: runtimeModelId,
              family: family,
            ),
    );

    await saveImportedModelEntry(model);

    return model;
  }

  Future<FilePickerResult?>
      _pickGgufFileWithFallback() async {
    try {
      return await _filePicker.pickFiles(
        allowMultiple: false,
        withData: false,
        type: FileType.custom,
        allowedExtensions: const ['gguf'],
      );
    } on PlatformException catch (error) {
      if (!_shouldFallbackToAnyPicker(error)) {
        rethrow;
      }

      return _filePicker.pickFiles(
        allowMultiple: false,
        withData: false,
        type: FileType.any,
      );
    }
  }

  bool _shouldFallbackToAnyPicker(
    PlatformException error,
  ) {
    return Platform.isAndroid &&
        error.code ==
            _filePickerPlatformExceptionCode;
  }

  /// Removes a model safely without deleting a file selected from elsewhere.
  ///
  /// A GGUF imported with the file picker remains owned by its original
  /// directory: remove only its AIVEXUS registry entry. A downloaded GGUF is
  /// app-owned, so its private file is deleted and a custom URL entry is also
  /// removed. Active models must be switched away before removal.
  Future<void> deleteModel(AiModel model) async {
    if (await loadSelectedModelId() == model.id) {
      throw StateError(
        'Cambia prima il modello LOCAL attivo per poterlo rimuovere.',
      );
    }

    final prefs = await SharedPreferences.getInstance();
    if (model.isImportedModel) {
      final imported = await loadImportedModelEntries();
      // Perform a safe, verified cache deletion before unregistering so that
      // an I/O failure does not leave a large inaccessible orphan file.
      final cachedCopy = await _ownedPickerCacheCopy(model, imported);
      if (cachedCopy != null) {
        await cachedCopy.delete();
      }
      final remaining = imported.where((m) => m.id != model.id).toList();
      final stored = await prefs.setString(
        _importedModelsKey,
        jsonEncode(remaining.map(_modelToJson).toList()),
      );
      if (!stored) {
        throw StateError('Impossibile rimuovere il modello importato.');
      }
      return;
    }

    if (model.fileName.isEmpty ||
        p.basename(model.fileName) != model.fileName ||
        !model.fileName.toLowerCase().endsWith('.gguf')) {
      throw const DownloadException('Nome file GGUF non valido.');
    }

    final modelsDir = await _modelsDirectory();
    final normalizedDir = p.normalize(modelsDir.path);
    final localPath = p.normalize(p.join(normalizedDir, model.fileName));
    if (!p.isWithin(normalizedDir, localPath)) {
      throw const DownloadException('Percorso del modello non autorizzato.');
    }

    // Avoid deleting a file still referenced by another installed model.
    final entries = await getAvailableModels();
    if (entries.any((other) =>
        other.id != model.id &&
        !other.isImportedModel &&
        other.fileName == model.fileName &&
        other.isDownloaded)) {
      throw StateError(
        'Il file GGUF è condiviso con un altro modello installato.',
      );
    }

    final file = File(localPath);
    final partFile = File('$localPath.part');
    if (await file.exists()) {
      await file.delete();
    }
    if (await partFile.exists()) {
      await partFile.delete();
    }

    if (model.id == Qwen3VlReference.modelId) {
      final companionPath = p.join(normalizedDir, Qwen3VlReference.projector.fileName);
      for (final companion in [File(companionPath), File('$companionPath.part')]) {
        if (await companion.exists()) await companion.delete();
      }
    }

    if (model.source == 'custom_url') {
      final custom = await loadCustomModelEntries();
      final remaining = custom.where((m) => m.id != model.id).toList();
      final stored = await prefs.setString(
        _customModelsKey,
        jsonEncode(remaining.map(_modelToJson).toList()),
      );
      if (!stored) {
        throw StateError('Impossibile aggiornare i modelli personalizzati.');
      }
    }
  }


  /// Returns a removable file only when an imported model points at an
  /// app-owned `file_picker` cache *copy*. Never delete an external file.
  ///
  /// Symbolic links are rejected at the leaf and both paths are canonicalised
  /// to handle Android /data/data vs /data/user/0 aliases safely.
  Future<File?> _ownedPickerCacheCopy(
    AiModel model,
    List<AiModel> imported,
  ) async {
    final localPath = model.localPath;
    if (!model.isImportedModel ||
        localPath == null ||
        localPath.trim().isEmpty ||
        model.fileName.trim().isEmpty ||
        p.extension(localPath).toLowerCase() != '.gguf' ||
        p.basename(localPath) != model.fileName) {
      return null;
    }

    final cache = await getTemporaryDirectory();
    final pickerRoot = Directory(p.join(cache.path, 'file_picker'));
    if (!await pickerRoot.exists()) return null;
    final candidate = File(localPath);
    // Do not follow a symlink in the final path component.
    if (await FileSystemEntity.type(candidate.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }

    final rootPath = p.normalize(await pickerRoot.resolveSymbolicLinks());
    final candidatePath = p.normalize(await candidate.resolveSymbolicLinks());
    if (!p.isWithin(rootPath, candidatePath)) return null;

    for (final other in imported) {
      final otherPath = other.localPath;
      if (other.id == model.id ||
          otherPath == null ||
          otherPath.trim().isEmpty) {
        continue;
      }
      final otherFile = File(otherPath);
      if (await otherFile.exists() &&
          p.normalize(await otherFile.resolveSymbolicLinks()) == candidatePath) {
        throw StateError(
          'Questo file GGUF è utilizzato anche da un altro modello importato.',
        );
      }
    }
    return candidate;
  }

  // ── Export ─────────────────────────────────────────────────────────────────

  /// Exports every downloaded GGUF model to the same public model directory
  /// already used by the existing Voice/Model Management infrastructure.
  ///
  /// The operation does not delete or move the private copy. It creates a
  /// public-storage copy, so uninstall/reinstall recovery can reuse the files.
  ///
  /// Returns the number of successfully exported model files.
  Future<int> exportAllDownloadedModelsToPublicStorage({
    void Function(double progress)? onProgress,
  }) async {
    if (_exportInProgress) {
      throw const DownloadException('Un’esportazione è già in corso.');
    }
    _exportInProgress = true;
    try {
      return await _exportDownloadedModels(onProgress: onProgress);
    } finally {
      _exportInProgress = false;
    }
  }

  bool _exportInProgress = false;

  Future<int> _exportDownloadedModels({
    void Function(double progress)? onProgress,
  }) async {
    if (!Platform.isAndroid) {
      throw const DownloadException(
        'Esportazione modelli disponibile solo su Android.',
      );
    }

    final permissionGranted =
        await _checkAndRequestStoragePermissions();

    if (!permissionGranted) {
      throw const DownloadException(
        'Permessi di archiviazione negati.',
      );
    }

    final publicDir =
        await _pathResolver.ensurePublicModelsDirectory();

    final models = await getAvailableModels();

    final jobs = <_ExportCopyJob>[];

    final seenDestinations = <String>{};

    for (final model in models) {
      if (!model.isDownloaded) {
        continue;
      }

      if (model.validationStatus == ModelValidationStatus.invalidModel) {
        throw DownloadException(
          'Il modello ${model.displayName} non supera la validazione. '
          'Ripara il download prima di esportarlo.',
        );
      }

      final localPath =
          model.localPath?.trim();

      if (localPath == null ||
          localPath.isEmpty) {
        continue;
      }

      final source = await _resolveExportSource(
        model,
      );

      if (source == null ||
          !await source.exists()) {
        continue;
      }

      if (!source.path
          .toLowerCase()
          .endsWith('.gguf')) {
        continue;
      }

      final destination = File(
        p.join(
          publicDir.path,
          model.fileName,
        ),
      );

      if (!seenDestinations.add(
        destination.path,
      )) {
        continue;
      }

      jobs.add(
        _ExportCopyJob(
          source: source,
          destination: destination,
        ),
      );
    }

    if (jobs.isEmpty) {
      onProgress?.call(1.0);
      return 0;
    }

    var exported = 0;

    onProgress?.call(0.0);

    for (var index = 0;
        index < jobs.length;
        index++) {
      final job = jobs[index];

      await _copyFileWithProgress(
        source: job.source,
        destination: job.destination,
        onProgress: (fileProgress) {
          final aggregate =
              (index + fileProgress) /
                  jobs.length;

          onProgress?.call(
            aggregate
                .clamp(0.0, 1.0)
                .toDouble(),
          );
        },
      );

      exported++;

      onProgress?.call(
        ((index + 1) / jobs.length)
            .clamp(0.0, 1.0)
            .toDouble(),
      );
    }

    return exported;
  }

  Future<File?> _resolveExportSource(
    AiModel model,
  ) async {
    final localPath =
        model.localPath?.trim();

    if (localPath == null ||
        localPath.isEmpty) {
      return null;
    }

    try {
      final source = File(localPath);

      if (await source.exists()) {
        return source;
      }
    } catch (_) {
      // Fall through to RuntimeModelPathResolver.
    }

    try {
      final resolution =
          await _pathResolver.resolveForRead(
        fileName: p.basename(localPath),
        privateAbsolutePathHint: localPath,
      );

      if (resolution.exists) {
        return resolution.file;
      }
    } catch (_) {
      // Export should skip one inaccessible model rather than abort
      // the entire export operation.
    }

    return null;
  }

  Future<bool>
      _checkAndRequestStoragePermissions() async {
    if (!Platform.isAndroid) {
      return true;
    }

    if (await Permission
            .manageExternalStorage
            .isGranted ||
        await Permission.storage.isGranted) {
      return true;
    }

    final manageStatus =
        await Permission
            .manageExternalStorage
            .request();

    if (manageStatus.isGranted) {
      return true;
    }

    final storageStatus =
        await Permission.storage.request();

    return storageStatus.isGranted;
  }

  Future<void> _copyFileWithProgress({
    required File source,
    required File destination,
    required void Function(double progress)
        onProgress,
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

    final tempDestination =
        File('${destination.path}.part');

    if (await tempDestination.exists()) {
      await tempDestination.delete();
    }

    final sink = tempDestination.openWrite();

    var copiedBytes = 0;

    try {
      await for (final chunk
          in source.openRead()) {
        sink.add(chunk);

        copiedBytes += chunk.length;

        onProgress(
          (copiedBytes / totalBytes)
              .clamp(0.0, 1.0)
              .toDouble(),
        );
      }

      await sink.flush();
    } finally {
      await sink.close();
    }

    // Verify before replacing an existing backup. Stream the hashes rather
    // than loading multi-gigabyte models into memory.
    final sourceDigest = await sha256.bind(source.openRead()).first;
    final copyDigest = await sha256.bind(tempDestination.openRead()).first;
    if (await tempDestination.length() != totalBytes ||
        sourceDigest != copyDigest) {
      await tempDestination.delete();
      throw const DownloadException('Verifica della copia esportata fallita.');
    }

    // Android replaces an existing file on rename, preserving the old backup
    // until the new copy has been completely written and verified.
    await tempDestination.rename(
      destination.path,
    );

    onProgress(1.0);
  }

  // ── Version check ──────────────────────────────────────────────────────────

  Future<List<AiModel>> checkForUpdates(
    List<AiModel> currentModels,
  ) async {
    try {
      final response = await _dio.get<String>(
        AppConstants.modelVersionManifestUrl,
        options: Options(
          receiveTimeout:
              const Duration(seconds: 30),
        ),
      );

      if (response.statusCode != 200 ||
          response.data == null) {
        return <AiModel>[];
      }

      final manifest =
          jsonDecode(response.data!)
              as Map<String, dynamic>;

      final updates = <AiModel>[];

      for (final model in currentModels) {
        if (!model.isDownloaded) {
          continue;
        }

        final remoteVersion =
            manifest[model.id]?['version']
                as String?;

        if (remoteVersion != null &&
            remoteVersion != model.version) {
          updates.add(
            model.copyWith(
              version: remoteVersion,
            ),
          );
        }
      }

      return updates;
    } catch (_) {
      return <AiModel>[];
    }
  }

  // ── Selection persistence ───────────────────────────────────────────────────

  Future<void> saveSelectedModel(
    String modelId,
  ) async {
    final prefs =
        await SharedPreferences.getInstance();

    final saved = await prefs.setString(
      AppConstants.prefSelectedModel,
      modelId,
    );
    if (!saved) {
      throw StateError('Impossibile salvare il modello selezionato. Riprova.');
    }
  }

  Future<String?> loadSelectedModelId() async {
    final prefs =
        await SharedPreferences.getInstance();

    return prefs.getString(
      AppConstants.prefSelectedModel,
    );
  }

  Future<void> markOnboardingDone() async {
    final prefs =
        await SharedPreferences.getInstance();

    await prefs.setBool(
      AppConstants.prefOnboardingDone,
      true,
    );
  }

  Future<bool> isOnboardingDone() async {
    final prefs =
        await SharedPreferences.getInstance();

    return prefs.getBool(
          AppConstants.prefOnboardingDone,
        ) ??
        false;
  }

  // ── Custom model persistence ───────────────────────────────────────────────

  static const String _customModelsKey =
      'custom_models';

  static const String _importedModelsKey =
      'imported_models';

  Future<void> saveCustomModelEntry(
    AiModel model,
  ) async {
    final prefs =
        await SharedPreferences.getInstance();

    final current =
        await loadCustomModelEntries();

    final updated = <AiModel>[
      ...current.where(
        (m) => m.id != model.id,
      ),
      model,
    ];

    final json = jsonEncode(
      updated.map(_modelToJson).toList(),
    );

    await prefs.setString(
      _customModelsKey,
      json,
    );
  }

  Future<List<AiModel>>
      loadCustomModelEntries() async {
    final prefs =
        await SharedPreferences.getInstance();

    return _loadStoredModelEntries(
      prefs,
      _customModelsKey,
    );
  }

  Future<void> saveImportedModelEntry(
    AiModel model,
  ) async {
    final prefs =
        await SharedPreferences.getInstance();

    final current =
        await loadImportedModelEntries();

    final updated = <AiModel>[
      ...current.where(
        (m) => m.id != model.id,
      ),
      model,
    ];

    final json = jsonEncode(
      updated.map(_modelToJson).toList(),
    );

    await prefs.setString(
      _importedModelsKey,
      json,
    );
  }

  Future<List<AiModel>>
      loadImportedModelEntries() async {
    final prefs =
        await SharedPreferences.getInstance();

    return _loadStoredModelEntries(
      prefs,
      _importedModelsKey,
    );
  }

  Map<String, dynamic> _modelToJson(
    AiModel model,
  ) {
    return <String, dynamic>{
      'id': model.id,
      'displayName': model.displayName,
      'fileName': model.fileName,
      'downloadUrl': model.downloadUrl,
      'version': model.version,
      'sizeBytes': model.sizeBytes,
      'sizeCategory': model.sizeCategory,
      'description': model.description,
      'localPath': model.localPath,
      'platformTarget': model.platformTarget,
      'source': model.source,
      'importedAt':
          model.importedAt?.toIso8601String(),
      'externalUri': model.externalUri,
      'runtimeModelId': model.runtimeModelId,
      'detectedFamily': model.detectedFamily,
    };
  }

  AiModel _modelFromJson(
    Map<String, dynamic> json,
  ) {
    return AiModel(
      id: json['id'] as String,
      displayName:
          json['displayName'] as String,
      fileName:
          json['fileName'] as String,
      downloadUrl:
          json['downloadUrl'] as String,
      version:
          json['version'] as String,
      sizeBytes:
          (json['sizeBytes'] as num)
              .toInt(),
      sizeCategory:
          json['sizeCategory'] as String?,
      description:
          json['description'] as String,
      isDownloaded: true,
      localPath:
          json['localPath'] as String?,
      platformTarget:
          json['platformTarget'] as String?,
      source:
          (json['source'] as String?) ??
              'custom_url',
      importedAt:
          _parseDateTime(
            json['importedAt']
                as String?,
          ),
      externalUri:
          json['externalUri'] as String?,
      runtimeModelId:
          json['runtimeModelId'] as String?,
      detectedFamily:
          json['detectedFamily'] as String?,
    );
  }

  // ── Validation ─────────────────────────────────────────────────────────────

  Future<_ModelFileValidationResult>
      _validateModelPath(
    String path, {
    bool treatMissingAsMissing = false,
  }) async {
    if (path.trim().isEmpty) {
      return const _ModelFileValidationResult(
        ModelValidationStatus.invalidModel,
        message:
            'Selected model file path is empty.',
      );
    }

    if (Qwen3VlReference.isProjectorName(p.basename(path))) {
      return const _ModelFileValidationResult(
        ModelValidationStatus.invalidModel,
        message: 'A multimodal projector is not a standalone language model.',
      );
    }

    if (!path
        .toLowerCase()
        .endsWith('.gguf')) {
      return const _ModelFileValidationResult(
        ModelValidationStatus.invalidModel,
        message:
            'Selected model is not a GGUF file.',
      );
    }

    return _validateModelFileDetailed(
      File(path),
      treatMissingAsMissing:
          treatMissingAsMissing,
    );
  }

  Future<ModelValidationStatus>
      _validateModelFile(
    File file, {
    bool treatMissingAsMissing = false,
  }) async {
    final result =
        await _validateModelFileDetailed(
      file,
      treatMissingAsMissing:
          treatMissingAsMissing,
    );

    return result.status;
  }

  Future<_ModelFileValidationResult>
      _validateModelFileDetailed(
    File file, {
    bool treatMissingAsMissing = false,
  }) async {
    try {
      if (!await file.exists()) {
        return _ModelFileValidationResult(
          treatMissingAsMissing
              ? ModelValidationStatus.missingFile
              : ModelValidationStatus.invalidModel,
          message:
              'Selected model file does not exist.',
        );
      }

      final length = await file.length();

      if (length < _ggufMagic.length) {
        return const _ModelFileValidationResult(
          ModelValidationStatus.invalidModel,
          message:
              'Selected model file is empty or truncated.',
        );
      }

      final raf = await file.open();

      try {
        final header =
            Uint8List(_ggufMagic.length);

        await raf.readInto(header);

        for (var i = 0;
            i < _ggufMagic.length;
            i++) {
          if (header[i] !=
              _ggufMagic[i]) {
            return const _ModelFileValidationResult(
              ModelValidationStatus.invalidModel,
              message:
                  'Selected model has an invalid GGUF header.',
            );
          }
        }
      } finally {
        await raf.close();
      }

      final reference = Qwen3VlReference.assetForName(p.basename(file.path));
      if (reference != null && !await _matchesReferenceAsset(file, reference)) {
        return const _ModelFileValidationResult(
          ModelValidationStatus.invalidModel,
          message: 'Pinned GGUF size or SHA-256 mismatch.',
        );
      }
      return const _ModelFileValidationResult(
        ModelValidationStatus.validatedOk,
      );
    } catch (_) {
      return const _ModelFileValidationResult(
        ModelValidationStatus.invalidModel,
        message:
            'Selected model file is not readable.',
      );
    }
  }

  // ── Helpers ─────────────────────────────────────────────────────────────────

  Future<bool> _matchesReferenceAsset(
    File file, Qwen3VlReferenceAsset asset,
  ) => _referenceVerifier.matches(file, asset);

  Future<AiModel> _refreshStoredModel(
    AiModel model,
  ) async {
    final path = model.localPath;

    if (path == null ||
        path.trim().isEmpty) {
      return model.copyWith(
        isDownloaded:
            model.isImportedModel,
        validationStatus:
            model.isImportedModel
                ? ModelValidationStatus
                    .missingFile
                : ModelValidationStatus
                    .notDownloaded,
        sizeCategory:
            model.sizeCategory ??
                _inferSizeCategory(
                  fileName: model.fileName,
                  sizeBytes:
                      model.sizeBytes,
                  runtimeModelId:
                      model.runtimeModelId ??
                          model.id,
                  family:
                      model.detectedFamily,
                ),
      );
    }

    final resolution =
        await _pathResolver.resolveForRead(
      fileName: p.basename(path),
      privateAbsolutePathHint: path,
    );

    final resolvedPath =
        resolution.file.path;

    final exists =
        resolution.exists;

    if (!exists &&
        !model.isImportedModel) {
      return model.copyWith(
        isDownloaded: false,
        validationStatus:
            ModelValidationStatus
                .notDownloaded,
        localPath: path,
        sizeCategory:
            model.sizeCategory ??
                _inferSizeCategory(
                  fileName: model.fileName,
                  sizeBytes:
                      model.sizeBytes,
                  runtimeModelId:
                      model.runtimeModelId ??
                          model.id,
                  family:
                      model.detectedFamily,
                ),
      );
    }

    final validation =
        await _validateModelPath(
      resolvedPath,
      treatMissingAsMissing:
          model.isImportedModel,
    );

    final isReference = Qwen3VlReference.assetForName(model.fileName) ==
        Qwen3VlReference.model;
    final verifiedStatus = isReference && validation.status == ModelValidationStatus.validatedOk &&
        !await _matchesReferenceAsset(File(resolvedPath), Qwen3VlReference.model)
        ? ModelValidationStatus.invalidModel : validation.status;
    final isMissing =
        verifiedStatus ==
            ModelValidationStatus
                .missingFile;

    return model.copyWith(
      isDownloaded:
          model.isImportedModel
              ? true
              : !isMissing,
      validationStatus: verifiedStatus,
      runtimeModelId: isReference ? Qwen3VlReference.modelId : model.runtimeModelId,
      localPath:
          exists ? resolvedPath : path,
      sizeBytes:
          await _safeFileLength(
        resolvedPath,
        fallback: model.sizeBytes,
      ),
      // Re-project only the same valid imported file with the old erroneous
      // display label. Do not write prefs, replace a selected record, or
      // change the compatibility alias or any source path.
      sizeCategory: model.isImportedModel &&
              model.sizeCategory == '1.7B' &&
              verifiedStatus == ModelValidationStatus.validatedOk &&
              p.equals(path, resolvedPath) &&
              p.basename(path).toLowerCase() == model.fileName.toLowerCase() &&
              _claimedQwen3SmallTier(model.fileName, model.runtimeModelId)
          ? '0.6B'
          : model.sizeCategory ??
              _inferSizeCategory(
                fileName: model.fileName,
                sizeBytes: model.sizeBytes,
                runtimeModelId: model.runtimeModelId ?? model.id,
                family: model.detectedFamily,
              ),
    );
  }

  Future<List<AiModel>>
      _loadStoredModelEntries(
    SharedPreferences prefs,
    String key,
  ) async {
    final raw = prefs.getString(key);

    if (raw == null) {
      return <AiModel>[];
    }

    try {
      final list =
          jsonDecode(raw) as List<dynamic>;

      return list
          .map(
            (entry) =>
                _modelFromJson(
              entry as Map<String, dynamic>,
            ),
          )
          .toList();
    } catch (_) {
      return <AiModel>[];
    }
  }

  static DateTime? _parseDateTime(
    String? value,
  ) {
    if (value == null ||
        value.trim().isEmpty) {
      return null;
    }

    return DateTime.tryParse(value);
  }

  Future<int> _safeFileLength(
    String path, {
    required int fallback,
  }) async {
    try {
      return await File(path).length();
    } catch (_) {
      return fallback;
    }
  }

  Future<String> _normalizePath(
    String path,
  ) async {
    try {
      return await File(path)
          .resolveSymbolicLinks();
    } catch (_) {
      return File(path).absolute.path;
    }
  }

  String _buildModelFingerprint({
    String? path,
    String? identifier,
  }) {
    return '${identifier ?? ''}|${path ?? ''}'
        .toLowerCase();
  }

  String? _inferModelFamily(
    String fileName,
  ) {
    final normalized =
        fileName.toLowerCase();

    if (normalized.contains('deepseek')) {
      return 'deepseek';
    }

    if (normalized.contains('qwen')) {
      return 'qwen';
    }

    if (normalized.contains('phi')) {
      return 'phi';
    }

    if (normalized.contains('llama')) {
      return 'llama';
    }

    if (normalized.contains('gemma')) {
      return 'gemma';
    }

    if (normalized.contains(
      'starcoder',
    )) {
      return 'starcoder';
    }

    return null;
  }

  String? _inferRuntimeModelId({
    required String fileName,
    required int sizeBytes,
    String? family,
  }) {
    final normalized =
        fileName.toLowerCase();

    if (Qwen3VlReference.assetForName(fileName) == Qwen3VlReference.model) {
      return Qwen3VlReference.modelId;
    }
    // Never collapse a VL Instruct import into the text-only Qwen3 4B ID.
    if (Qwen3VlReference.isInstruct(fileName)) return fileName;

    final has7b =
        normalized.contains('7b') ||
        sizeBytes >= 3500000000;

    switch (family) {
      case 'deepseek':
        if (normalized.contains(
          'coder',
        )) {
          return has7b
              ? 'deepseek_coder_6_7b_instruct'
              : 'deepseek_r1_1_5b';
        }

        return has7b
            ? 'deepseek_r1_7b'
            : 'deepseek_r1_1_5b';

      case 'qwen':
        if (normalized.contains(
          'coder',
        )) {
          return has7b
              ? 'qwen2_5_coder_7b_instruct'
              : 'qwen2_5_3b_instruct';
        }

        if (normalized.contains('qwen3')) {
          if (normalized.contains('8b')) {
            return 'qwen3_8b';
          }

          if (normalized.contains('4b')) {
            return 'qwen3_4b';
          }

          return 'qwen3_1_7b';
        }

        return has7b
            ? 'qwen2_5_coder_7b_instruct'
            : 'qwen2_5_3b_instruct';

      case 'phi':
        return 'phi3_5_mini';

      case 'llama':
        if (normalized.contains('3.2')) {
          if (normalized.contains('3b')) {
            return 'llama3_2_3b';
          }

          return 'llama3_2_1b';
        }

        return 'llama_1b';

      case 'gemma':
        return normalized.contains('2b')
            ? 'gemma_2b_it'
            : 'gemma_2b';

      case 'starcoder':
        return 'starcoder2_3b';

      default:
        return null;
    }
  }

  String? _inferPlatformTarget(
    String? runtimeModelId,
  ) {
    switch (runtimeModelId) {
      case 'deepseek_r1_1_5b':
      case 'phi3_5_mini':
      case 'llama_1b':
      case 'llama3_2_1b':
      case 'llama3_2_3b':
      case 'qwen3_1_7b':
      case 'qwen3_4b':
      case 'qwen2_5_3b_instruct':
      case 'starcoder2_3b':
        return 'android';

      case 'deepseek_r1_7b':
      case 'qwen3_8b':
      case 'deepseek_coder_6_7b_instruct':
      case 'qwen2_5_coder_7b_instruct':
        return 'windows';

      case 'deepseek_r1_14b':
      case 'deepseek_r1_32b':
        return 'windows';

      default:
        return 'all';
    }
  }

  /// Only the explicit Qwen3 0.6B filename token supplies this display tier.
  /// This is not a GGUF metadata measurement, and never changes the legacy
  /// Qwen3 compatibility ID (used by runtime/prompt policies).
  bool _claimedQwen3SmallTier(String fileName, String? runtimeModelId) =>
      runtimeModelId == 'qwen3_1_7b' &&
      RegExp(r'(?:^|[-_.\s])qwen3[-_]0[._]6b(?=[-_.\s]|$)',
              caseSensitive: false)
          .hasMatch(fileName);

  String? _inferSizeCategory({
    required String fileName,
    required int sizeBytes,
    String? runtimeModelId,
    String? family,
  }) {
    final normalized =
        fileName.toLowerCase();

    final id =
        (runtimeModelId ?? '')
            .toLowerCase();

    final familyName =
        (family ??
                _inferModelFamily(
                  fileName,
                ) ??
                '')
            .toLowerCase();

    if (id.contains('phi3_5') ||
        normalized.contains('phi-3.5') ||
        normalized.contains('phi3.5')) {
      return '4B';
    }

    if (id.contains(
      'deepseek_coder_6_7b',
    )) {
      return '6.7B';
    }

    if (familyName == 'starcoder') {
      return '3B';
    }

    if (familyName == 'phi') {
      return '4B';
    }

    if (id.contains(
      'qwen2_5_coder_7b',
    )) {
      return '7B';
    }

    if (id.contains(
      'qwen2_5_3b',
    )) {
      return '3B';
    }

    if (id.contains(
      'deepseek_r1_7b',
    )) {
      return '7B';
    }

    if (sizeBytes >= 7000000000) {
      return '7B+';
    }

    if (sizeBytes >= 3500000000) {
      return '4B+';
    }

    if (id.contains('qwen3_1_7b')) {
      return '1.7B';
    }

    if (id.contains('qwen3_4b')) {
      return '4B';
    }

    if (familyName == 'deepseek') {
      return '2B';
    }

    if (familyName == 'qwen') {
      return '2B';
    }

    if (familyName == 'gemma') {
      return '2B';
    }

    if (familyName == 'llama' ||
        normalized.contains('1b')) {
      return '1B';
    }

    if (sizeBytes >= 2000000000) {
      return '2B';
    }

    return '1B';
  }

  String _buildImportedDisplayName(
    String fileName,
    String? family,
  ) {
    final baseName =
        p.basenameWithoutExtension(
      fileName,
    ).replaceAll('_', ' ');

    if (baseName.trim().isNotEmpty) {
      return baseName;
    }

    return family == null
        ? 'Imported GGUF'
        : 'Imported ${family.toUpperCase()}';
  }

  String _buildImportedDescription(
    String fileName,
    String? family,
  ) {
    final prefix = family == null
        ? 'Imported GGUF from device storage'
        : 'Imported ${family.toUpperCase()} GGUF from device storage';

    return '$prefix · ${p.basename(fileName)}';
  }

  Future<String?>
      _persistAndroidDocumentUri(
    String? uri,
  ) async {
    if (!Platform.isAndroid ||
        uri == null ||
        uri.trim().isEmpty ||
        !uri.startsWith('content://')) {
      return uri;
    }

    try {
      return await _androidChannel
              .invokeMethod<String>(
        'persistDocumentUriPermission',
        <String, dynamic>{
          'uri': uri,
        },
      ) ??
          uri;
    } on MissingPluginException {
      return uri;
    } on PlatformException {
      return uri;
    }
  }

  Future<Directory>
      _modelsDirectory() async {
    final base =
        await getApplicationDocumentsDirectory();

    final dir =
        Directory('${base.path}/models');

    if (!await dir.exists()) {
      await dir.create(
        recursive: true,
      );
    }

    return dir;
  }

}

class _DownloadResult {
  const _DownloadResult({
    required this.path,
    required this.sizeBytes,
    required this.status,
  });

  final String path;
  final int sizeBytes;
  final ModelValidationStatus status;
}

class _ExportCopyJob {
  const _ExportCopyJob({
    required this.source,
    required this.destination,
  });

  final File source;
  final File destination;
}

