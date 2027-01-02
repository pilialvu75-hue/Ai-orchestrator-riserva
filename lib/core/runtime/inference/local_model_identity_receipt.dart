import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';

/// Local diagnostics only. Never add these events to publicLogProjection.
/// Selection and resolved-file receipts are distinct: a successful local
/// request is not proof of the native file's parameter count or contents.
abstract final class LocalModelIdentityReceipt {
  static String _safe(String? value, {int limit = 80}) {
    if (value == null || value.length > limit ||
        RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$').firstMatch(value)?.end != value.length) {
      return 'unknown';
    }
    return value;
  }

  static String selection(AiModel model, String? previousCatalogId) {
    final catalog = _safe(model.id);
    final previous = previousCatalogId == null ? 'none' : _safe(previousCatalogId);
    final changed = previous != 'none' && previous != 'unknown' &&
        catalog != 'unknown' && previous != catalog;
    final size = model.sizeCategory;
    final label = size != null && size.length <= 12 &&
        RegExp(r'^\d+(?:\.\d+)?B\+?$').firstMatch(size)?.end == size.length
        ? size : 'unknown';
    return '[LOCAL_MODEL_SELECTION_RECEIPT] catalog_id=$catalog '
        'runtime_alias=${_safe(model.effectiveRuntimeModelId)} '
        'previous_catalog_id=$previous changed=$changed '
        'filename=${_safe(model.fileName, limit: 128)} bytes=${model.sizeBytes} '
        'size_label=$label evidence=selected_request_terminal';
  }

  // The caller supplies only the resolved basename and an already observed
  // file length, after the existing path-keyed native session active gate.
  // This is not a digest or a metadata/physical-device qualification.
  static String nativeFile({
    required String runtimeAlias,
    required String fileName,
    required int observedBytes,
  }) =>
      '[LOCAL_NATIVE_FILE_RECEIPT] runtime_alias=${_safe(runtimeAlias)} '
      'filename=${_safe(fileName, limit: 128)} observed_bytes=$observedBytes '
      'evidence=resolved_file_session_active';
}
