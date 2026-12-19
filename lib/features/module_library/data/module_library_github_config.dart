import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:ai_orchestrator/features/module_library/data/module_library_build_repository.dart';

final class ModuleLibraryGitHubConfigStore {
  ModuleLibraryGitHubConfigStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _clientIdKey =
      'ai_orchestrator.module_library.github.client_id.v1';

  static const String _buildRepositoryKey =
      'ai_orchestrator.workshop.github.private_build_repository.v1';

  final FlutterSecureStorage _storage;

  Future<String?> loadBuildRepository() async =>
      normalizeWorkshopBuildRepository(
        await _storage.read(key: _buildRepositoryKey),
      );

  Future<void> saveBuildRepository(String input) async {
    if (input.trim().isEmpty) {
      await _storage.delete(key: _buildRepositoryKey);
      return;
    }
    final value = normalizeWorkshopBuildRepository(input);
    if (value == null) {
      throw const FormatException(
        'Usa proprietario/repository e non la Module Library pubblica.',
      );
    }
    await _storage.write(key: _buildRepositoryKey, value: value);
  }

  Future<String?> loadClientId() async {
    final value = (await _storage.read(key: _clientIdKey))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> saveClientId(String clientId) async {
    final normalized = clientId.trim();
    if (normalized.isEmpty) {
      throw const FormatException('GitHub App client id is required.');
    }
    await _storage.write(key: _clientIdKey, value: normalized);
  }

  Future<void> clearClientId() => _storage.delete(key: _clientIdKey);
}
