import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_llama_runtime.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_credential_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_provider_catalog.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_assistant_runtime_bundle.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/modules/hybrid_cloud_consent_settings_page.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;
import 'package:ai_orchestrator/core/runtime/inference/nvidia_nim_large_models.dart';
import 'package:ai_orchestrator/features/settings/presentation/cloud_provider_access_summary.dart';
import 'package:ai_orchestrator/features/settings/presentation/widgets/cloud_provider_access_card.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/modules/custom_cloud_providers_page.dart';

class AiModePage extends StatefulWidget {
  const AiModePage({
    super.key,
    required this.settingsService,
  });

  final AiRuntimeSettingsService settingsService;

  @override
  State<AiModePage> createState() => _AiModePageState();
}

class _AiModePageState extends State<AiModePage> {
  late final AiRuntimeSettingsService _settingsService;
  final CloudCredentialStore _credentialStore = CloudCredentialStore.instance;
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _consentAccountController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _budgetController = TextEditingController();

  AiRuntimeMode _runtimeMode = AiRuntimeMode.hybrid;
  CloudSpendingMode _spendingMode = CloudSpendingMode.complexTasksOnly;
  String _provider = 'openAi';
  bool _loading = true;
  bool _saving = false;
  bool _savingCpuOnly = false;
  bool _obscureSecret = true;
  bool _automaticPublicWeb = false;

  @override
  void initState() {
    super.initState();
    _settingsService = widget.settingsService;
    _loadPrefs();
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _consentAccountController.dispose();
    _modelController.dispose();
    _budgetController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final provider = _settingsService.activeProvider;
    final budget = _settingsService.cloudBudgetLimit;

    if (!mounted) return;
    setState(() {
      _runtimeMode = _settingsService.runtimeMode;
      _automaticPublicWeb = _settingsService.automaticPublicWeb;
      _provider = provider;
      _consentAccountController.text =
          _credentialStore.snapshotFor(provider).accountId ?? '';
      _spendingMode = _settingsService.cloudSpendingMode;
      _modelController.text = _settingsService.cloudModelFor(provider);
      _budgetController.text = budget?.toString() ?? '';
      _loading = false;
    });
  }

  void _selectProvider(String provider) {
    setState(() {
      _provider = provider;
      _apiKeyController.clear();
      _consentAccountController.text =
          _credentialStore.snapshotFor(provider).accountId ?? '';
      _modelController.text = _settingsService.cloudModelFor(provider);
      _obscureSecret = true;
    });
  }

  Future<void> _manageCustomProviders() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const CustomCloudProvidersPage(),
      ),
    );
    if (!mounted) return;

    final providers = CloudProviderCatalog.supportedProviders;
    final next = providers.contains(_provider)
        ? _provider
        : _settingsService.activeProvider;
    _selectProvider(providers.contains(next) ? next : 'openAi');
  }

  Future<void> _setAutoParticipation(bool enabled) async {
    if (_saving) return;
    try {
      await _settingsService.setCloudProviderParticipatesInAuto(
        _provider,
        enabled,
      );
      if (!mounted) return;
      setState(() {});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('AUTO provider setting error: $error')),
      );
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);

    try {
      await _settingsService.setRuntimeMode(_runtimeMode);
      await _settingsService.setAutomaticPublicWeb(_automaticPublicWeb);
      await _settingsService.setActiveProvider(_provider);
      await _settingsService.setCloudModel(
        _provider,
        _modelController.text,
      );
      await _settingsService.setCloudSpendingMode(_spendingMode);

      final budget = double.tryParse(
        _budgetController.text.trim().replaceAll(',', '.'),
      );
      await _settingsService.setCloudBudgetLimit(budget);

      final secret = _apiKeyController.text.trim();
      if (secret.isNotEmpty) {
        // Bind the optional human-entered label to this exact key generation.
        // A later replacement rotates the protected consent epoch.
        await _credentialStore.setApiKey(
          _provider,
          secret,
          accountId: _consentAccountController.text.trim().isEmpty
              ? null
              : _consentAccountController.text.trim(),
        );
        _apiKeyController.clear();
      }

      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.t('settings_saved'))),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cloud settings error: $error')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openCloudConsentSettings() async {
    final bundle = di.sl.isRegistered<HybridCloudAssistantRuntimeBundle>()
        ? di.sl<HybridCloudAssistantRuntimeBundle>()
        : null;
    if (bundle == null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const HybridCloudConsentSettingsPage(),
        ),
      );
      return;
    }
    try {
      final principal = await bundle.identity.openSession();
      if (!await bundle.identity
          .isAuthorized(principal.ownerId, principal.sessionId)) {
        throw StateError('Protected local session cannot be verified');
      }
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => HybridCloudConsentSettingsPage(
            manager: bundle.consent,
            ownerId: principal.ownerId,
            sessionId: principal.sessionId,
            credentials: _credentialStore,
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.t('cloud_permission_failed'))),
      );
    }
  }

  Future<void> _removeCredential() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _credentialStore.remove(_provider);
      _apiKeyController.clear();
      if (mounted) setState(() {});
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  CloudCredentialSnapshot get _credential =>
      _credentialStore.snapshotFor(_provider);

  CloudProviderDefinition get _definition =>
      CloudProviderCatalog.definitionFor(_provider)!;

  CloudProviderAccessSummary get _accessSummary =>
      CloudProviderAccessSummary.forProvider(_provider)!;

  String _spendingLabel(CloudSpendingMode mode) {
    switch (mode) {
      case CloudSpendingMode.freeOnly:
        return 'Free only';
      case CloudSpendingMode.prepaidOnly:
        return 'Prepaid only';
      case CloudSpendingMode.budgetLimit:
        return 'Budget limit';
      case CloudSpendingMode.confirmBeforeSpending:
        return 'Confirm before spending';
      case CloudSpendingMode.complexTasksOnly:
        return 'Paid only for complex work';
      case CloudSpendingMode.unrestricted:
        return 'Allow automatic paid requests';
    }
  }

  String _spendingDescription() {
    switch (_spendingMode) {
      case CloudSpendingMode.complexTasksOnly:
        return 'Automatic routing is free-first. Paid providers may be used only '
            'for coding, debugging, architecture or other complex reasoning '
            'when no usable free route can serve the request.';
      case CloudSpendingMode.unrestricted:
        return 'Automatic Cloud requests are enabled. Provider charges can '
            'apply according to your provider account.';
      case CloudSpendingMode.freeOnly:
      case CloudSpendingMode.prepaidOnly:
      case CloudSpendingMode.budgetLimit:
      case CloudSpendingMode.confirmBeforeSpending:
        return 'Automatic paid Cloud requests stay blocked until the selected '
            'policy can be verified. Free Cloud and Local fallback remain available.';
    }
  }

  Future<void> _setWindowsCpuOnly(bool enabled, String errorLabel) async {
    if (_savingCpuOnly) return;
    setState(() => _savingCpuOnly = true);
    try {
      await _settingsService.setWindowsAssistantCpuOnly(enabled);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorLabel)));
      }
    } finally {
      if (mounted) setState(() => _savingCpuOnly = false);
    }
  }

  String _credentialStatusText() {
    final snapshot = _credential;
    if (!snapshot.configured) return 'Not configured';
    if (snapshot.isExpired) return 'Credential expired';
    if (snapshot.fromEnvironmentFallback) return 'Configured by environment';
    if (snapshot.kind == CloudCredentialKind.oauthAccessToken) {
      return 'OAuth connected';
    }
    return 'API key stored securely';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cpuLabels = switch (Localizations.localeOf(context).languageCode) {
      'it' => ('Solo CPU per la chat locale', 'Si applica alla prossima risposta locale, senza CUDA o Vulkan.', 'Impossibile salvare questa impostazione.'),
      'fr' => ('CPU uniquement pour le chat local', 'S’applique à la prochaine réponse locale, sans CUDA ni Vulkan.', 'Impossible d’enregistrer ce paramètre.'),
      'es' => ('Solo CPU para el chat local', 'Se aplica a la próxima respuesta local, sin CUDA ni Vulkan.', 'No se pudo guardar este ajuste.'),
      _ => ('CPU only for local chat', 'Applies to the next local response, without CUDA or Vulkan.', 'Could not save this setting.'),
    };
    final showWindowsCpu = !kIsWeb && Platform.isWindows &&
        WindowsLlamaRuntime.isModernWindows(Platform.operatingSystemVersion);
    final webLabels = switch (Localizations.localeOf(context).languageCode) {
      'it' => ('Ricerca pubblica automatica', 'Consenti l’invio automatico a DuckDuckGo di domande pubbliche brevi. Non invia cronologia, memoria o documenti. Le domande dubbie restano escluse. Nessun popup per le ricerche ammesse.'),
      'fr' => ('Recherche publique automatique', 'Autorise l’envoi automatique de courtes questions publiques à DuckDuckGo. Historique, mémoire et documents exclus. Les questions douteuses restent exclues.'),
      'es' => ('Búsqueda pública automática', 'Permite enviar automáticamente preguntas públicas breves a DuckDuckGo. Excluye historial, memoria y documentos. Las consultas dudosas se excluyen.'),
      _ => ('Automatic public search', 'Allow short public questions to be sent automatically to DuckDuckGo. History, memory and documents are excluded. Ambiguous queries remain excluded.'),
    };
    return Scaffold(
      backgroundColor: const Color(0xFF0D0D0D),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D0D0D),
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          l10n.t('ai_mode'),
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFF8AB4F8)),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
              children: [
                Text(
                  l10n.t('runtime_routing_description'),
                  style: const TextStyle(color: Colors.white70, height: 1.4),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _ModeChip(
                      label: l10n.t('local_ai_mode'),
                      selected: _runtimeMode == AiRuntimeMode.local,
                      onTap: () =>
                          setState(() => _runtimeMode = AiRuntimeMode.local),
                    ),
                    _ModeChip(
                      label: l10n.t('cloud_ai_mode'),
                      selected: _runtimeMode == AiRuntimeMode.cloud,
                      onTap: () =>
                          setState(() => _runtimeMode = AiRuntimeMode.cloud),
                    ),
                    _ModeChip(
                      label: l10n.t('hybrid_ai_mode'),
                      selected: _runtimeMode == AiRuntimeMode.hybrid,
                      onTap: () =>
                          setState(() => _runtimeMode = AiRuntimeMode.hybrid),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                if (showWindowsCpu)
                  SwitchListTile.adaptive(
                    key: const Key('windows-assistant-cpu-only'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(cpuLabels.$1, style: const TextStyle(color: Colors.white)),
                    subtitle: Text(cpuLabels.$2, style: const TextStyle(color: Colors.white70)),
                    value: _settingsService.windowsAssistantCpuOnly,
                    onChanged: _savingCpuOnly ? null :
                        (value) => _setWindowsCpuOnly(value, cpuLabels.$3),
                  ),
                ListTile(
                  key: const Key('cloud-consents-entry'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.shield_outlined),
                  title: Text(l10n.t('cloud_permission_title')),
                  subtitle: Text(l10n.t('cloud_permission_local_note')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _openCloudConsentSettings,
                ),
                SwitchListTile.adaptive(
                  key: const Key('automatic-public-web'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(webLabels.$1, style: const TextStyle(color: Colors.white)),
                  subtitle: Text(webLabels.$2, style: const TextStyle(color: Colors.white70)),
                  value: _automaticPublicWeb,
                  onChanged: _saving ? null : (value) =>
                      setState(() => _automaticPublicWeb = value),
                ),
                const SizedBox(height: 28),
                const _SectionTitle('Cloud providers'),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: _provider,
                  dropdownColor: const Color(0xFF1F1F1F),
                  decoration: const InputDecoration(
                    labelText: 'Preferred provider',
                    labelStyle: TextStyle(color: Colors.white70),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                  items: CloudProviderCatalog.supportedProviders
                      .map(
                        (provider) => DropdownMenuItem<String>(
                          value: provider,
                          child: Text(
                            CloudProviderCatalog.definitionFor(provider)!
                                .displayName,
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: _saving
                      ? null
                      : (value) {
                          if (value != null) _selectProvider(value);
                        },
                ),
                const SizedBox(height: 10),
                CloudProviderAccessCard(summary: _accessSummary),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Partecipa ad AUTO',
                    style: TextStyle(color: Colors.white),
                  ),
                  subtitle: const Text(
                    'Se disattivato, questo provider viene escluso dal routing '
                    'automatico. Rimane sempre selezionabile in MANUALE.',
                    style: TextStyle(color: Colors.white54, height: 1.3),
                  ),
                  value: _settingsService.cloudProviderParticipatesInAuto(
                    _provider,
                  ),
                  onChanged: _saving ? null : _setAutoParticipation,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _saving ? null : _manageCustomProviders,
                    icon: const Icon(Icons.add_link),
                    label: const Text('Add / manage custom providers'),
                  ),
                ),
                const Text(
                  'Compatible providers can be added without an app update. '
                  'Choose Free or Paid when creating the profile; AUTO will '
                  'apply the same spend-safe policy.',
                  style: TextStyle(color: Colors.white54, height: 1.35),
                ),
                const SizedBox(height: 12),
                _StatusRow(
                  label: _credentialStatusText(),
                  positive: _credential.configured && !_credential.isExpired,
                ),
                if (_definition.supportsOAuth) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'OAuth is supported by this provider. API key/BYOK remains '
                    'available until an OAuth client is configured for this app.',
                    style: TextStyle(color: Colors.white54, height: 1.35),
                  ),
                ],
                const SizedBox(height: 12),
                if (_provider == 'openAi' || _provider == 'gemini') ...[
                  TextField(
                    key: const Key('cloud-consent-account-label'),
                    controller: _consentAccountController,
                    autocorrect: false,
                    enableSuggestions: false,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'Account label for Cloud consent',
                      helperText: 'For internal HYBRID QA: save this label together '
                          'with a new API key. A label is not provider login proof.',
                      helperMaxLines: 3,
                      helperStyle: TextStyle(color: Colors.white54),
                      labelStyle: TextStyle(color: Colors.white70),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _apiKeyController,
                  obscureText: _obscureSecret,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'New API key / credential',
                    helperText: _credential.configured
                        ? 'Leave blank to keep the stored credential.'
                        : 'Saved in encrypted device storage.',
                    helperStyle: const TextStyle(color: Colors.white54),
                    labelStyle: const TextStyle(color: Colors.white70),
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      onPressed: () =>
                          setState(() => _obscureSecret = !_obscureSecret),
                      icon: Icon(
                        _obscureSecret ? Icons.visibility : Icons.visibility_off,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                ),
                if (_credential.configured) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _saving ? null : _removeCredential,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Remove stored credential'),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (_provider == 'nvidiaNim') ...<Widget>[
                  const Text(
                    'NVIDIA NIM · prototipi Cloud avanzati',
                    style: TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  for (final model in NvidiaNimLargeModels.prototypeOptions)
                    RadioListTile<String>(
                      dense: true,
                      title: Text(
                        NvidiaNimLargeModels.labels[model] ?? model,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        model,
                        style: const TextStyle(color: Colors.white54),
                      ),
                      value: model,
                      groupValue: NvidiaNimLargeModels.isKnownPrototype(
                        _modelController.text,
                      )
                          ? _modelController.text
                          : null,
                      onChanged: _saving
                          ? null
                          : (selected) {
                              if (selected == null) return;
                              setState(() => _modelController.text = selected);
                            },
                    ),
                  const Text(
                    'Questi modelli condividono la credenziale NVIDIA NIM. '
                    'Sono disponibili per test/prototipazione, non '
                    'automaticamente gratuiti per uso commerciale. '
                    'In Hybrid valgono i consensi Cloud, le autorizzazioni '
                    'di spesa e la scelta esplicita del provider.',
                    style: TextStyle(color: Colors.white54, height: 1.3),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _modelController,
                  autocorrect: false,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'Model',
                    helperText: 'Default: ${_definition.defaultModel}',
                    helperStyle: const TextStyle(color: Colors.white54),
                    labelStyle: const TextStyle(color: Colors.white70),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 28),
                const _SectionTitle('Spending policy'),
                const SizedBox(height: 10),
                DropdownButtonFormField<CloudSpendingMode>(
                  value: _spendingMode,
                  dropdownColor: const Color(0xFF1F1F1F),
                  decoration: const InputDecoration(
                    labelText: 'Cloud spending',
                    labelStyle: TextStyle(color: Colors.white70),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                  items: CloudSpendingMode.values
                      .map(
                        (mode) => DropdownMenuItem<CloudSpendingMode>(
                          value: mode,
                          child: Text(_spendingLabel(mode)),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: _saving
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _spendingMode = value);
                          }
                        },
                ),
                if (_spendingMode == CloudSpendingMode.budgetLimit) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _budgetController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'Budget limit',
                      labelStyle: TextStyle(color: Colors.white70),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  _spendingDescription(),
                  style: TextStyle(
                    color: _spendingMode == CloudSpendingMode.unrestricted
                        ? Colors.orangeAccent
                        : Colors.white54,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(l10n.t('save')),
                  ),
                ),
              ],
            ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.label, required this.positive});

  final String label;
  final bool positive;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          positive ? Icons.check_circle_outline : Icons.info_outline,
          color: positive ? Colors.greenAccent : Colors.white54,
          size: 18,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ],
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: const Color(0xFF8AB4F8).withValues(alpha: 0.25),
      labelStyle: TextStyle(
        color: selected ? const Color(0xFF8AB4F8) : Colors.white70,
      ),
      backgroundColor: const Color(0xFF1F1F1F),
      side: BorderSide(
        color: selected ? const Color(0xFF8AB4F8) : Colors.white24,
      ),
    );
  }
}
