import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

bool _isLocalTransition(String? notice) => const {
  'hybrid_fallback:network_lost',
  'hybrid_fallback:provider_unavailable',
  'hybrid_fallback:consent_denied',
}.contains(notice);

// Exact cold admission message emitted before native model allocation.
// Do not change the lifetime or layout of generic errors or HYBRID notices.
bool _isAndroidColdVulkanRefusal(String? message) =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android &&
    (message?.startsWith('Memoria insufficiente per avviare Vulkan: ') ?? false);

String _runtimeNoticeText(BuildContext context, String notice) {
  final lang = Localizations.localeOf(context).languageCode;
  return switch (notice) {
    'hybrid_fallback:network_lost' => switch (lang) {
      'fr' => 'Connexion Cloud interrompue · LOCAL actif',
      'en' => 'Cloud connection lost · LOCAL active',
      'es' => 'Conexión Cloud perdida · LOCAL activo',
      _ => 'Connessione Cloud interrotta · LOCAL attivo',
    },
    'hybrid_fallback:provider_unavailable' => switch (lang) {
      'fr' => 'Fournisseur indisponible · LOCAL actif',
      'en' => 'Provider unavailable · LOCAL active',
      'es' => 'Proveedor no disponible · LOCAL activo',
      _ => 'Provider non disponibile · LOCAL attivo',
    },
    'hybrid_fallback:consent_denied' => switch (lang) {
      'fr' => 'Consentement Cloud refusé · LOCAL actif',
      'en' => 'Cloud consent not granted · LOCAL active',
      'es' => 'Consentimiento Cloud denegado · LOCAL activo',
      _ => 'Consenso Cloud non concesso · LOCAL attivo',
    },
    _ => notice,
  };
}


/// A runtime notice is a state transition, not a notification per token.
/// Keep its lifetime bounded even when an action/accessibility keeps a snackbar
/// open. New runtime notices replace transient notifications instead of queuing.
class RuntimeNoticePresenter {
  String? _lastMessage;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _active;
  Timer? _expiry;

  void update(BuildContext context, String? message, {SnackBarAction? action}) {
    final normalized = message?.trim();
    final next = normalized == null || normalized.isEmpty ? null : normalized;
    if (next == _lastMessage) return;
    _lastMessage = next;
    _expiry?.cancel();
    _active?.close();
    _active = null;
    if (next == null) return;
    final transition = _isLocalTransition(next);
    final lifetime = Duration(seconds: transition ? 3 : 6);

    final messenger = ScaffoldMessenger.of(context);
    // A queued snackbar cannot be closed through its controller until visible.
    // Runtime feedback supersedes old transient notifications on this screen.
    messenger.clearSnackBars();
    messenger.removeCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: Text(_runtimeNoticeText(context, next),
            maxLines: transition ? 2 : 3, overflow: TextOverflow.ellipsis),
        // Floating snackbars anchor above Scaffold.bottomNavigationBar rather
        // than covering the chat composer on Windows and mobile.
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        backgroundColor: transition
            ? Theme.of(context).colorScheme.surfaceContainerHighest
            : Theme.of(context).colorScheme.error,
        showCloseIcon: !transition,
        duration: lifetime,
        action: transition ? null : action,
      ),
    );
    _active = controller;
    controller.closed.then((_) {
      if (identical(_active, controller)) {
        _active = null;
        _expiry?.cancel();
      }
    });
    // Bound the lifetime even if SnackBarAction keeps the notice persistent.
    _expiry = Timer(lifetime, controller.close);
  }

  void dispose() {
    _expiry?.cancel();
    // Scaffold disposal owns removal; avoid ancestor lookups during teardown.
    _active = null;
  }
}


/// In-flow runtime feedback: never paints over the chat input or queues overlays.
class InlineRuntimeNotice extends StatefulWidget {
  const InlineRuntimeNotice({
    super.key,
    required this.message,
    this.settingsLabel,
    this.onSettings,
    this.onVulkanExperiment,
  });

  final String? message;
  final String? settingsLabel;
  final VoidCallback? onSettings;
  final VoidCallback? onVulkanExperiment;

  @override
  State<InlineRuntimeNotice> createState() => _InlineRuntimeNoticeState();
}

class _InlineRuntimeNoticeState extends State<InlineRuntimeNotice> {
  Timer? _timer;
  String? _message;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant InlineRuntimeNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final trimmed = widget.message?.trim();
    final next = trimmed == null || trimmed.isEmpty ? null : trimmed;
    if (next == _message) return;
    _timer?.cancel();
    _message = next;
    _visible = next != null;
    if (_visible && !_isAndroidColdVulkanRefusal(next)) {
      _timer = Timer(Duration(seconds: _isLocalTransition(next) ? 3 : 6), _dismiss);
    }
  }

  void _dismiss() {
    _timer?.cancel();
    if (mounted && _visible) setState(() => _visible = false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final transition = _isLocalTransition(_message);
    final memoryRefusal = _isAndroidColdVulkanRefusal(_message);
    final foreground = transition ? colors.onSurface : colors.onErrorContainer;
    return Material(
      key: const Key('inline-runtime-notice'),
      color: transition ? colors.surfaceContainerHighest : colors.errorContainer,
      child: Row(
        children: [
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                _runtimeNoticeText(context, _message!),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: foreground),
              ),
            ),
          ),
          if (memoryRefusal)
            IconButton(
              key: const ValueKey('android-cold-vulkan-details'),
              tooltip: 'Leggi il messaggio completo',
              color: foreground,
              onPressed: () {
                final refusal = _message!;
                showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Memoria del modello locale'),
                    content: SingleChildScrollView(
                      child: SelectableText(refusal),
                    ),
                    actions: [
                      if (widget.onVulkanExperiment != null)
                        TextButton(
                          key: const ValueKey('android-vulkan-experiment-open'),
                          onPressed: () {
                            Navigator.of(context).pop();
                            widget.onVulkanExperiment?.call();
                          },
                          child: const Text('Prova una volta'),
                        ),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Chiudi'),
                      ),
                    ],
                  ),
                );
              },
              icon: const Icon(Icons.info_outline),
            ),
          if (!transition && widget.onSettings != null)
            IconButton(
              tooltip: widget.settingsLabel,
              color: foreground,
              onPressed: () {
                _dismiss();
                widget.onSettings?.call();
              },
              icon: const Icon(Icons.settings),
            ),
          IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            color: foreground,
            onPressed: _dismiss,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}
