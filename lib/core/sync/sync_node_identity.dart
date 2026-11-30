import 'dart:math';

/// Generate a 128-bit random device identifier, independent of wall time.
String generateSyncNodeId() {
  final random = Random.secure();
  return List.generate(16, (_) => random.nextInt(256)
      .toRadixString(16).padLeft(2, '0')).join();
}

/// Resolve the identity before registering any sync services.
/// Preserve existing identifiers verbatim; never publish an unconfirmed new ID.
Future<String> resolveSyncNodeId({
  required String? Function() read,
  required Future<bool> Function(String) persist,
  required Future<void> Function() reload,
  required String Function() generate,
}) async {
  await reload();
  final existing = read();
  if (existing != null && existing.isNotEmpty) return existing;

  final candidate = generate();
  try {
    if (!await persist(candidate)) {
      throw StateError('Unable to persist sync node identity.');
    }
    await reload();
    if (read() != candidate) {
      throw StateError('Unable to verify persisted sync node identity.');
    }
    return candidate;
  } catch (_) {
    // SharedPreferences can optimistically update its in-memory cache even
    // when the platform write fails. Refresh before a later retry.
    try {
      await reload();
    } catch (_) {
      // Preserve the original storage failure.
    }
    rethrow;
  }
}
