import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/features/settings/presentation/widgets/hybrid_cloud_consent_review_dialog.dart';
import 'package:flutter/material.dart';

typedef HybridCloudChatConsentChoices =
    Map<HybridDisclosureScope, HybridCloudConsentChoice>;

/// Presentation-side bridge to the existing translated Cloud review dialog.
///
/// A review belongs to the *visible chat session*, NOT to the unrelated,
/// device-local identity session used by the consent storage. The bridge
/// never authorizes a request: it only returns user choices to the protected
/// consent manager. Missing UI, closed Chat, inactive send and overlapping
/// dialogs all fail closed. No Cloud transport is registered here.
///
/// Source-only milestone: the production CloudRuntimeProvider has not been
/// switched to the opt-in consent-gated transport.
final class HybridCloudChatConsentGateway {
  HybridCloudChatConsentGateway._();

  static final HybridCloudChatConsentGateway instance =
      HybridCloudChatConsentGateway._();

  _ChatConsentHost? _host;
  _PendingCloudReview? _pending;
  int _revision = 0;

  /// Register the ChatPage whose BuildContext owns the visible navigation.
  ///
  /// The returned identity token must be used to detach. A stale Chat page
  /// cannot detach a newer page that took over the active UI.
  Object bind({
    required BuildContext context,
    required String Function() activeSessionId,
    required bool Function() isSending,
  }) {
    invalidate();
    final host = _ChatConsentHost(
      context: context,
      activeSessionId: activeSessionId,
      isSending: isSending,
    );
    _host = host;
    return host;
  }

  void unbind(Object identity) {
    if (identical(_host, identity)) {
      _host = null;
      invalidate();
    }
  }

  /// Called on navigation, session restoration and cancellation. It revokes
  /// any pending UI response and removes ONLY the exact Cloud review route,
  /// never an unrelated modal, drawer or page. The manager still performs its
  /// own one-use permission and cancellation-token verification.
  void invalidate() {
    _revision++;
    final pending = _pending;
    _pending = null;
    if (pending == null) return;
    if (pending.navigator.mounted && pending.route.isActive) {
      pending.navigator.removeRoute(pending.route);
    }
  }

  Future<HybridCloudChatConsentChoices> ask({
    required String chatSessionId,
    required HybridCloudConsentReview review,
    required bool Function() isRequestActive,
  }) async {
    final host = _host;
    if (host == null || _pending != null || !_valid(
      host, chatSessionId, isRequestActive,
    )) {
      return <HybridDisclosureScope, HybridCloudConsentChoice>{};
    }
    final navigator = Navigator.maybeOf(host.context, rootNavigator: true);
    if (navigator == null || !navigator.mounted) {
      return <HybridDisclosureScope, HybridCloudConsentChoice>{};
    }
    final revision = _revision;
    final route = DialogRoute<HybridCloudChatConsentChoices>(
      context: host.context,
      barrierDismissible: true,
      builder: (_) => HybridCloudConsentReviewDialog(review: review),
    );
    final pending = _PendingCloudReview(navigator, route);
    _pending = pending;
    try {
      final result = await navigator.push(route);
      if (_revision != revision ||
          !identical(_host, host) ||
          !identical(_pending, pending) ||
          !_valid(host, chatSessionId, isRequestActive)) {
        return <HybridDisclosureScope, HybridCloudConsentChoice>{};
      }
      return result == null
          ? <HybridDisclosureScope, HybridCloudConsentChoice>{}
          : Map<HybridDisclosureScope, HybridCloudConsentChoice>.unmodifiable(
              result,
            );
    } catch (_) {
      // Disposed navigation and UI errors cannot become an approval.
      return <HybridDisclosureScope, HybridCloudConsentChoice>{};
    } finally {
      if (identical(_pending, pending)) _pending = null;
    }
  }

  /// Capture a visible send lifetime without presenting a dialog.
  /// This is not permission itself: the caller must check the independent
  /// persistent Web setting and public-query admission on every use.
  bool Function()? activeWebLease(String chatSessionId) {
    final host = _host;
    if (host == null || _pending != null ||
        !_valid(host, chatSessionId, () => true)) return null;
    final revision = _revision;
    return () => revision == _revision && identical(_host, host) &&
        _valid(host, chatSessionId, () => true);
  }

  /// Separate Web review: only the displayed query may leave the device.
  /// No Cloud model/account permission is created or reused.
  /// A lease becomes invalid when the original chat/navigation is cancelled.
  Future<bool Function()?> askWeb({
    required String chatSessionId,
    required String query,
    bool directLink = false,
  }) async {
    final host = _host;
    if (host == null || _pending != null ||
        !_valid(host, chatSessionId, () => true)) return null;
    final navigator = Navigator.maybeOf(host.context, rootNavigator: true);
    if (navigator == null || !navigator.mounted) return null;
    final revision = _revision;
    bool active() => _revision == revision &&
        identical(_host, host) && _valid(host, chatSessionId, () => true);
    final language = Localizations.localeOf(host.context).languageCode;
    final labels = directLink ? switch (language) {
      'it' => ('Aprire il collegamento pubblico?',
        'AIVEXUS aprirà soltanto il collegamento mostrato e gli eventuali reindirizzamenti pubblici consentiti. Nessun dato della conversazione verrà inviato a un modello Cloud.',
        'Annulla', 'Apri collegamento'),
      'fr' => ('Ouvrir le lien public ?',
        'AIVEXUS ouvrira uniquement le lien affiché et les redirections publiques autorisées. Aucun contenu de la conversation ne sera envoyé à un modèle Cloud.',
        'Annuler', 'Ouvrir le lien'),
      'es' => ('¿Abrir el enlace público?',
        'AIVEXUS abrirá solo el enlace mostrado y las redirecciones públicas permitidas. No enviará contenido de la conversación a un modelo Cloud.',
        'Cancelar', 'Abrir enlace'),
      _ => ('Open public link?',
        'AIVEXUS will open only the displayed link and permitted public redirects. No conversation content will be sent to a Cloud model.',
        'Cancel', 'Open link'),
    } : switch (language) {
      'it' => ('Autorizzare la ricerca Web?',
        'Solo la ricerca qui sotto verrà inviata a DuckDuckGo. AIVEXUS potrà aprire fino a quattro pagine pubbliche risultanti (le due alternative solo se entrambe le prime letture falliscono). Cronologia, memoria e documenti non verranno inviati al motore di ricerca. La risposta sarà elaborata in locale.',
        'Annulla', 'Consenti questa ricerca'),
      'fr' => ('Autoriser la recherche Web ?',
        'Seule la requête ci-dessous sera envoyée à DuckDuckGo. AIVEXUS pourra ouvrir jusqu’à quatre pages publiques parmi les résultats (deux autres seulement si les premières lectures échouent). Historique, mémoire et documents ne seront pas envoyés au moteur de recherche. La réponse sera produite localement.',
        'Annuler', 'Autoriser cette recherche'),
      'es' => ('¿Autorizar la búsqueda web?',
        'Solo la consulta de abajo se enviará a DuckDuckGo. AIVEXUS podrá abrir hasta cuatro páginas públicas de los resultados (dos alternativas solo si fallan ambas primeras lecturas). El historial, la memoria y los documentos no se enviarán al buscador. La respuesta se elaborará localmente.',
        'Cancelar', 'Permitir esta búsqueda'),
      _ => ('Allow Web search?',
        'Only the query below will be sent to DuckDuckGo. AIVEXUS may open up to four public result pages (two alternatives only if both initial reads fail). History, memory and documents will not be sent to the search engine. The answer will be generated locally.',
        'Cancel', 'Allow this search'),
    };
    final route = DialogRoute<bool>(
      context: host.context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: Text(labels.$1),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(labels.$2), const SizedBox(height: 12),
            SelectableText(query)],
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: Text(labels.$3)),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            child: Text(labels.$4)),
        ],
      ),
    );
    final pending = _PendingCloudReview(navigator, route);
    _pending = pending;
    try {
      final result = await navigator.push(route);
      if (result != true || !identical(_pending, pending) || !active()) {
        return null;
      }
      return active;
    } catch (_) {
      return null;
    } finally {
      if (identical(_pending, pending)) _pending = null;
    }
  }

  bool _valid(
    _ChatConsentHost host,
    String sessionId,
    bool Function() isRequestActive,
  ) {
    if (!host.context.mounted || sessionId.trim().isEmpty) return false;
    try {
      return host.activeSessionId() == sessionId &&
          host.isSending() &&
          isRequestActive();
    } catch (_) {
      return false;
    }
  }
}

final class _ChatConsentHost {
  const _ChatConsentHost({
    required this.context,
    required this.activeSessionId,
    required this.isSending,
  });

  final BuildContext context;
  final String Function() activeSessionId;
  final bool Function() isSending;
}

final class _PendingCloudReview {
  const _PendingCloudReview(this.navigator, this.route);

  final NavigatorState navigator;
  final Route<dynamic> route;
}
