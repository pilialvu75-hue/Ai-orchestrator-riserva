/// Exact third-party artifact identities; these are not the official Qwen weights.
final class Qwen3VlReferenceAsset {
  const Qwen3VlReferenceAsset(this.fileName, this.sizeBytes, this.sha256);
  final String fileName;
  final int sizeBytes;
  final String sha256;

  String get downloadUrl => '${Qwen3VlReference.downloadBase}$fileName';
}

/// Intake contract only. Download integrity does not certify native vision,
/// language quality, tool calling, memory safety or physical-device readiness.
abstract final class Qwen3VlReference {
  static const modelId = 'qwen3_vl_4b_instruct_abliterated';
  static const revision = '7fee02c320e4659f50ca147996fade097a0e4f74';
  static const downloadBase =
      'https://huggingface.co/mradermacher/Qwen3-VL-4B-Instruct-abliterated-GGUF/resolve/$revision/';
  static const model = Qwen3VlReferenceAsset(
    'Qwen3-VL-4B-Instruct-abliterated.Q4_K_M.gguf',
    2497282560,
    '1378a7def11ebe800ccd881b09a00a432a08bd5b0d507ed83c0ffb05010f16f5',
  );
  static const projector = Qwen3VlReferenceAsset(
    'Qwen3-VL-4B-Instruct-abliterated.mmproj-Q8_0.gguf',
    453974688,
    'c6966d7484a889335a1648760b31b5dbd8c829dac61b1ac6ff33562381dd8aa0',
  );
  static const totalBytes = 2951257248;

  /// Execute the exact pair sequentially. The caller owns a single cancellation
  /// lease spanning both transfers; the result is published only after both pass.
  static Future<T> downloadPair<T>({
    required void Function() checkActive,
    required Future<T> Function(Qwen3VlReferenceAsset asset) download,
  }) async {
    checkActive();
    final result = await download(model);
    checkActive();
    await download(projector);
    checkActive();
    return result;
  }

  static bool isInstruct(String identity) {
    final normalized = identity.trim().toLowerCase().replaceAll('_', '-');
    return normalized.contains('qwen3-vl-') &&
        normalized.contains('instruct') &&
        !normalized.contains('thinking');
  }

  static bool isProjectorName(String name) =>
      RegExp(r'(^|[._-])mmproj([._-]|$)', caseSensitive: false)
          .hasMatch(name);

  static Qwen3VlReferenceAsset? assetForName(String name) {
    final normalized = name.toLowerCase().replaceFirst(RegExp(r'\.part$'), '');
    for (final asset in [model, projector]) {
      if (normalized == asset.fileName.toLowerCase()) return asset;
    }
    return null;
  }
}
