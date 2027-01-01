import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'workshop_web_account_page.dart';
import 'workshop_web_joined_app_page.dart';

enum WorkshopWebAccessState {
  owner,
  client,
  uninvited,
  enrollmentPaused,
  loginRequired,
  originForbidden,
  accessDenied,
  unavailable,
}

/// Only a successful, verified server status can unlock a workspace. Network
/// failures and access errors are not evidence that the account needs an invite.
final class WorkshopWebAccessResult {
  const WorkshopWebAccessResult._(this.state, {this.scope, this.testerMenus, this.availableTesterMenus});

  final WorkshopWebAccessState state;
  final String? scope;
  /// Null means the established, non-profiled legacy workspace.
  final Set<String>? testerMenus;
  final Set<String>? availableTesterMenus;
  bool get owner => state == WorkshopWebAccessState.owner;
  bool get allowed => owner || state == WorkshopWebAccessState.client;
  bool get canClaimInvitation => state == WorkshopWebAccessState.uninvited;
}

/// Reuse the same origin and Cloudflare Access session. Never send an identity,
/// grant, role, or owner email supplied by the browser.
Future<WorkshopWebAccessResult> readWorkshopWebAccess({
  http.Client? client,
  Uri? baseUri,
  Duration timeout = const Duration(seconds: 10),
}) async {
  const unavailable = WorkshopWebAccessResult._(WorkshopWebAccessState.unavailable);
  try {
    final endpoint = (baseUri ?? Uri.base).resolve('/api/cantiere/access/status');
    const headers = {
      'Accept': 'application/json',
      'X-Requested-With': 'XMLHttpRequest',
    };
    final response = await (client == null
        ? http.get(endpoint, headers: headers)
        : client.get(endpoint, headers: headers)).timeout(timeout);
    if (response.statusCode == 401) {
      return const WorkshopWebAccessResult._(WorkshopWebAccessState.loginRequired);
    }
    if (response.statusCode == 403) {
      Object? data;
      try {
        data = jsonDecode(response.body);
      } catch (_) {
        // A non-JSON Access error is still a denial, not an invitation.
      }
      return WorkshopWebAccessResult._(
        data is Map && data['ok'] == false && data['error'] == 'origin_forbidden'
            ? WorkshopWebAccessState.originForbidden
            : WorkshopWebAccessState.accessDenied,
      );
    }
    if (response.statusCode != 200) return unavailable;
    final data = jsonDecode(response.body);
    if (data is! Map || data['ok'] != true) return unavailable;
    final role = data['role'];
    final canUseStudio = data['canUseStudio'];
    if (role == 'owner' && canUseStudio == true) {
      return const WorkshopWebAccessResult._(WorkshopWebAccessState.owner);
    }
    final scope = data['storageScope'];
    if (role == 'client' && canUseStudio == true &&
        data['clientEnabled'] == true && scope is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(scope)) {
      if (data.containsKey('menus')) {
        final rawMenus = data['menus'], rawAvailable = data['availableMenus'];
        const valid = {'app', 'cad', 'game', 'image', 'comic'};
        const implemented = {'cad', 'image', 'comic'};
        if (rawMenus is! List || rawAvailable is! List ||
            !rawMenus.every((menu) => menu is String && valid.contains(menu)) ||
            !rawAvailable.every((menu) => menu is String && implemented.contains(menu) && rawMenus.contains(menu))) return unavailable;
        return WorkshopWebAccessResult._(WorkshopWebAccessState.client, scope: scope,
          testerMenus: Set<String>.unmodifiable(rawMenus.cast<String>()),
          availableTesterMenus: Set<String>.unmodifiable(rawAvailable.cast<String>()));
      }
      return WorkshopWebAccessResult._(WorkshopWebAccessState.client, scope: scope);
    }
    if (canUseStudio == false && data['clientEnabled'] == false &&
        (role == 'client' || role == 'uninvited')) {
      return const WorkshopWebAccessResult._(WorkshopWebAccessState.enrollmentPaused);
    }
    if (role == 'uninvited' && canUseStudio == false &&
        data['clientEnabled'] == true) {
      return const WorkshopWebAccessResult._(WorkshopWebAccessState.uninvited);
    }
    return unavailable;
  } catch (_) {
    // Includes login HTML, invalid payload, timeout and network failure.
    // Fail closed rather than loading the owner's browser-local workspace.
    return unavailable;
  }
}

/// Access recovery screen, not an independent authorization layer. The main
/// bootstrap must re-verify status before opening the owner or client workspace.
class WorkshopWebAccessGatePage extends StatefulWidget {
  const WorkshopWebAccessGatePage({
    super.key,
    required this.access,
    required this.onRetry,
    this.baseUri,
    this.client,
  });

  final WorkshopWebAccessResult access;
  final Future<void> Function() onRetry;
  final Uri? baseUri;
  final http.Client? client;

  // This is the established production URL, not a configurable redirect.
  static final canonicalUri = Uri.parse('https://aivexus.pages.dev/');

  @override
  State<WorkshopWebAccessGatePage> createState() =>
      _WorkshopWebAccessGatePageState();
}

class _WorkshopWebAccessGatePageState extends State<WorkshopWebAccessGatePage> {
  final _invitation = TextEditingController();
  bool _busy = false;
  String? _message;

  Uri get _baseUri => widget.baseUri ?? Uri.base;

  bool get _showStableSite =>
      _baseUri.scheme == 'https' && _baseUri.port == 443 &&
      _baseUri.host.endsWith('.aivexus.pages.dev') &&
      _baseUri.userInfo.isEmpty &&
      (widget.access.state == WorkshopWebAccessState.originForbidden ||
          widget.access.state == WorkshopWebAccessState.loginRequired ||
          widget.access.state == WorkshopWebAccessState.accessDenied ||
          widget.access.state == WorkshopWebAccessState.unavailable);

  String get _statusMessage => switch (widget.access.state) {
    WorkshopWebAccessState.owner || WorkshopWebAccessState.client =>
      'Accesso verificato. Riprova.',
    WorkshopWebAccessState.uninvited =>
      'Cantiere riservato. Accedi con un account abilitato.',
    WorkshopWebAccessState.enrollmentPaused =>
      'Servizio clienti sospeso. Accesso riservato all’amministratore.',
    WorkshopWebAccessState.loginRequired =>
      'Sessione Cloudflare Access non verificata. Riprova oppure apri Account '
      'per disconnetterti e accedere di nuovo.',
    WorkshopWebAccessState.originForbidden =>
      'Questo indirizzo non è abilitato alla verifica di accesso del Cantiere. '
      'L’amministratore non deve richiedere un invito.',
    WorkshopWebAccessState.accessDenied =>
      'Accesso non verificato o non autorizzato. Riprova con il tuo account.',
    WorkshopWebAccessState.unavailable =>
      'Non è stato possibile verificare l’accesso. Riprova tra poco.',
  };

  Future<void> _retry() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.onRetry();
    } catch (_) {
      if (mounted) setState(() => _message = 'Verifica accesso non disponibile.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openStableSite() async {
    try {
      if (await launchUrl(WorkshopWebAccessGatePage.canonicalUri,
          webOnlyWindowName: '_self')) return;
    } catch (_) {
      // The exact stable URL is displayed for manual navigation.
    }
    if (mounted) setState(() => _message = 'Apri l’indirizzo stabile indicato.');
  }

  Future<void> _claim() async {
    if (_busy || !widget.access.canClaimInvitation) return;
    final id = _invitation.text.trim();
    if (!RegExp(r'^[a-f0-9-]{36}$').hasMatch(id)) {
      setState(() => _message = 'Inserisci il codice ricevuto dal proprietario.');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final endpoint = _baseUri.resolve('/api/cantiere/access/claim');
      const headers = {'Content-Type': 'application/json'};
      final body = jsonEncode({'invitationId': id});
      final client = widget.client;
      final response = await (client == null
          ? http.post(endpoint, headers: headers, body: body)
          : client.post(endpoint, headers: headers, body: body))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200 || response.statusCode == 401 ||
          response.statusCode == 403) {
        // The status check, not the claim response, unlocks the workspace.
        // On Access rejection, re-read status to show the appropriate screen.
        if (response.statusCode == 403 && mounted) {
          setState(() => _message = 'Invito non utilizzabile per questo account.');
        }
        await widget.onRetry();
        return;
      }
      if (mounted) setState(() => _message = response.statusCode >= 500
          ? 'Verifica dell’invito non disponibile.'
          : 'Invito non utilizzabile per questo account.');
    } catch (_) {
      if (mounted) setState(() => _message = 'Verifica dell’invito non disponibile.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void didUpdateWidget(covariant WorkshopWebAccessGatePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.access.state != widget.access.state) {
      _message = null;
      if (!widget.access.canClaimInvitation) _invitation.clear();
    }
  }

  @override
  void dispose() {
    _invitation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('AIVEXUS Web'), actions: [
      TextButton(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => const WorkshopWebAccountPage(),
        )),
        child: const Text('Account'),
      ),
    ]),
    body: Center(child: SingleChildScrollView(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 450),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_statusMessage),
          if (widget.access.canClaimInvitation) ...[
            TextField(controller: _invitation, maxLength: 36,
              decoration: const InputDecoration(labelText: 'Codice di invito'),
              onSubmitted: (_) => _claim()),
            FilledButton(onPressed: _busy ? null : _claim,
              child: const Text('Attiva accesso')),
          ],
          if (_showStableSite) ...[
            const SizedBox(height: 12),
            const Text('Questa è un’anteprima. Usa l’indirizzo stabile per il tuo accesso esistente.'),
            SelectableText(WorkshopWebAccessGatePage.canonicalUri.toString()),
            FilledButton(
              key: const Key('web_access_stable_site'),
              onPressed: _busy ? null : _openStableSite,
              child: const Text('Apri AIVEXUS Web'),
            ),
          ],
          OutlinedButton(
            key: const Key('web_access_retry'),
            onPressed: _busy ? null : _retry,
            child: Text(_busy ? 'Verifica accesso…' : 'Riprova'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const WorkshopWebJoinedAppPage(),
            )),
            child: const Text('Apri un’app condivisa'),
          ),
          if (_message != null) Text(_message!),
        ]),
      ),
    ))),
  );
}
