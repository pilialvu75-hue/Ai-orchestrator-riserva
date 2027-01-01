import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class WorkshopWebAccessAdminPage extends StatefulWidget {
  const WorkshopWebAccessAdminPage({super.key, this.client});

  final http.Client? client;

  @override
  State<WorkshopWebAccessAdminPage> createState() =>
      _WorkshopWebAccessAdminPageState();
}

class _WorkshopWebAccessAdminPageState
    extends State<WorkshopWebAccessAdminPage> {
  final _email = TextEditingController();
  late final _client = widget.client ?? http.Client();
  List<Map<String, dynamic>> _invites = [];
  int _days = 7;
  bool _busy = false;
  String? _message;
  Set<String> _studioPilotIds = {};
  bool _studioPilotEnabled = false;
  bool _studioPilotAvailable = false;
  bool _menuProfilesEnabled = false;
  bool _menuProfileSchema = false;
  bool _comicPilotEnabled = false;
  Set<String> _comicPilotIds = {};
  final Set<String> _menus = {'cad', 'image', 'comic'};
  static const _menuNames = {'app': 'App', 'cad': 'Stampa 3D', 'game': 'Game',
    'image': 'Immagini', 'comic': 'Fumetti'};

  @override
  void initState() {
    super.initState();
    _run(_load);
  }

  @override
  void dispose() {
    _email.dispose();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  Future<Map<String, dynamic>> _request(
    String endpoint, [Map<String, Object?>? payload]
  ) async {
    final url = Uri.base.resolve('/api/cantiere/access/$endpoint');
    final response = await (payload == null ? _client.get(url) : _client.post(
      url, headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload),
    )).timeout(const Duration(seconds: 15));
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (result is! Map<String, dynamic> || response.statusCode != 200 || result['ok'] != true) {
      final code = result is Map ? result['error'] : null;
      throw StateError(switch (code) {
        'client_service_paused' => 'Gli accessi degli utenti sono sospesi.',
        'invitation_conflict_or_limit' => 'Esiste già un invito valido oppure è stato raggiunto il limite.',
        'invalid_request' => 'Verifica l’indirizzo email e la durata.',
        'studio_pilot_disabled' => 'Risorse gratuite del collaudo non abilitate sul server.',
        'invitation_not_found' => 'Invito non attivo o non riconosciuto.',
        'owner_required' => 'Questa funzione è riservata all’amministratore.',
        _ => 'Gestione accessi non disponibile.',
      });
    }
    return result;
  }

  Future<void> _load() async {
    final result = await _request('invitations');
    final rows = (result['invitations'] as List).cast<Map<String, dynamic>>();
    if (mounted) setState(() {
      _invites = rows;
      _menuProfilesEnabled = result['menuProfilesEnabled'] == true;
      _menuProfileSchema = result['menuProfileSchema'] == true;
    });
    // Keep existing access management functional even before the new migration.
    try {
      final pilot = await _request('studio-pilot');
      if (mounted) setState(() {
        _studioPilotAvailable = true;
        _studioPilotIds = (pilot['invitationIds'] as List).cast<String>().toSet();
        _studioPilotEnabled = pilot['enabled'] == true;
        _comicPilotEnabled = pilot['comicEnabled'] == true;
        _comicPilotIds = (pilot['comicInvitationIds'] as List? ?? const []).cast<String>().toSet();
      });
    } catch (_) {
      if (mounted) setState(() {
        _studioPilotAvailable = false;
        _studioPilotIds = {};
        _studioPilotEnabled = false;
        _comicPilotEnabled = false;
        _comicPilotIds = {};
      });
    }
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      await task();
    } on StateError catch (error) {
      if (mounted) setState(() => _message = error.message.toString());
    } catch (_) {
      if (mounted) setState(() => _message = 'Gestione accessi non disponibile.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _run(() async {
    await _request('invitations', {'email': _email.text.trim(), 'expiresDays': _days,
      if (_menuProfilesEnabled) 'menus': _menuNames.keys.where(_menus.contains).toList(),
    });
    if (!mounted) return;
    _email.clear();
    setState(() {
      _message = 'Invito creato. Copia il codice per condividerlo.';
      _menus..clear()..addAll(['cad', 'image', 'comic']);
    });
    await _load();
  });

  Future<void> _revoke(Map<String, dynamic> invite) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoca accesso al Cantiere'),
        content: Text('Revocare l’invito per ${invite['recipientEmail']}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Revoca')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _run(() async {
      await _request('revoke', {'invitationId': invite['invitationId'] as String});
      if (mounted) setState(() => _message = 'Accesso al Cantiere revocato.');
      await _load();
    });
  }

  Future<void> _changeStudioPilot(Map<String, dynamic> invite) async {
    final id = invite['invitationId'] as String;
    final removing = _studioPilotIds.contains(id);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(removing ? 'Revoca collaudo IA' : 'Abilita collaudo IA 10+10'),
        content: Text(removing
            ? 'Revocare solo le risorse IA di questo invito? Gli altri accessi restano invariati.'
            : 'Abilitare solo Image Studio e stampa 3D per ${invite['recipientEmail']}? '
                'Fino a 10 operazioni immagini e 10 CAD al giorno per persona, '
                'entro la capacità gratuita condivisa. Reset a mezzanotte di Parigi.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Conferma')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _run(() async {
      await _request('studio-pilot', {'invitationId': id, 'granted': !removing});
      await _load();
    });
  }

  Future<void> _changeLegacyComicPilot(Map<String, dynamic> invite) async {
    final id = invite['invitationId'] as String;
    final removing = _comicPilotIds.contains(id);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(removing ? 'Revoca collaudo Fumetti' : 'Abilita collaudo Fumetti'),
        content: Text(removing
          ? 'Revocare solo Fumetti? Immagini, 3D e scadenza restano invariati.'
          : 'Abilitare Fumetti per ${invite['recipientEmail']} con quote gratuite dedicate? Gli altri permessi e la scadenza non cambiano.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Conferma')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await _request('studio-pilot', {'invitationId': id, 'comicGranted': !removing});
      await _load();
    });
  }

  String _date(Object? value) {
    final timestamp = value is String ? DateTime.tryParse(value)?.toLocal() : null;
    if (timestamp == null) return '—';
    final local = MaterialLocalizations.of(context);
    return '${local.formatShortDate(timestamp)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(timestamp))}';
  }

  @override
  Widget build(BuildContext context) {
    final active = _invites.where((invite) => invite['status'] == 'accepted').length;
    final online = _invites.where((invite) => invite['online'] == true).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Gestione accessi'), actions: [
        IconButton(tooltip: 'Aggiorna', onPressed: _busy ? null : () => _run(_load),
          icon: const Icon(Icons.refresh)),
      ]),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text('$active utenti abilitati · $online attivi negli ultimi 150 secondi'),
        const SizedBox(height: 16),
        TextField(controller: _email, enabled: !_busy,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'Email Cloudflare del destinatario')),
        DropdownButton<int>(
          value: _days,
          onChanged: _busy ? null : (days) { if (days != null) setState(() => _days = days); },
          items: [1, 7, 14, 30].map((days) => DropdownMenuItem(
            value: days, child: Text(_menuProfilesEnabled ? 'Tempo per accettare: $days giorni' : 'Durata: $days giorni'),
          )).toList(),
        ),
        if (_menuProfileSchema && !_menuProfilesEnabled)
          const Text('Nuovi inviti tester sospesi; gli inviti esistenti sono ancora revocabili.'),
        if (_menuProfilesEnabled) ...[
          const Text('Permessi tester (dopo l’accettazione fino a revoca)'),
          for (final entry in _menuNames.entries) CheckboxListTile(
            key: ValueKey('tester_menu_${entry.key}'),
            value: _menus.contains(entry.key),
            title: Text(entry.value),
            subtitle: ['app', 'game'].contains(entry.key)
                ? const Text('Disponibilità futura, non abilita oggi il servizio.')
                : entry.key == 'comic' && !_comicPilotEnabled ? const Text('Disponibile dopo verifica delle quote gratuite.') : null,
            onChanged: _busy ? null : (selected) => setState(() {
              if (selected == true) { _menus.add(entry.key); } else { _menus.remove(entry.key); }
            }),
          ),
        ],
        Align(alignment: Alignment.centerLeft, child: FilledButton(
          onPressed: _busy || (_menuProfileSchema && !_menuProfilesEnabled) ? null : _create, child: const Text('Crea invito'),
        )),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Text(_message!),
        const Divider(),
        if (_studioPilotEnabled)
          const Text('Collaudo IA: fino a 10 immagini + 10 CAD al giorno per tester, capacità gratuita condivisa. Reset 00:00 Parigi.')
        else if (_studioPilotAvailable)
          const Text('Collaudo IA: risorse gratuite non abilitate sul server.'),
        for (final invite in _invites) ListTile(
          title: Text(invite['recipientEmail'] as String),
          subtitle: Text('${switch (invite['status']) {
            'accepted' => invite['online'] == true ? 'Attivo ora' : 'Abilitato',
            'pending' => 'In attesa',
            'revoked' => 'Revocato',
            _ => 'Scaduto',
          }} · ${invite['persistsAfterAcceptance'] == true && invite['status'] == 'accepted' ? 'Fino a revoca' : 'Scadenza ${_date(invite['expiresAt'])}'}\nUltima presenza ${_date(invite['lastSeenAt'])}${invite['menus'] is List ? '\nMenu: ${(invite['menus'] as List).map((menu) => _menuNames[menu] ?? menu).join(', ')}' : ''}'),
          trailing: Wrap(children: [
            if (invite['status'] == 'accepted' && invite['menus'] == null &&
                (_studioPilotEnabled || _studioPilotIds.contains(invite['invitationId'])))
              IconButton(
                tooltip: _studioPilotIds.contains(invite['invitationId'])
                    ? 'Revoca collaudo IA 10+10' : 'Abilita collaudo IA 10+10',
                icon: Icon(_studioPilotIds.contains(invite['invitationId'])
                    ? Icons.auto_awesome : Icons.auto_awesome_outlined),
                onPressed: _busy ? null : () => _changeStudioPilot(invite),
              ),
            if (invite['status'] == 'accepted' && invite['menus'] == null &&
                (_comicPilotEnabled || _comicPilotIds.contains(invite['invitationId'])))
              IconButton(
                tooltip: _comicPilotIds.contains(invite['invitationId']) ? 'Revoca collaudo Fumetti' : 'Abilita collaudo Fumetti',
                icon: Icon(_comicPilotIds.contains(invite['invitationId']) ? Icons.auto_stories : Icons.auto_stories_outlined),
                onPressed: _busy ? null : () => _changeLegacyComicPilot(invite),
              ),
            if (invite['status'] == 'pending') IconButton(
              tooltip: 'Copia codice', icon: const Icon(Icons.copy),
              onPressed: _busy ? null : () => _run(() async {
                await Clipboard.setData(ClipboardData(text: invite['invitationId'] as String));
                if (mounted) setState(() => _message = 'Codice copiato.');
              }),
            ),
            if (invite['status'] == 'pending' || invite['status'] == 'accepted') IconButton(
              tooltip: 'Revoca accesso', icon: const Icon(Icons.block),
              onPressed: _busy ? null : () => _revoke(invite),
            ),
          ]),
        ),
      ]),
    );
  }
}
