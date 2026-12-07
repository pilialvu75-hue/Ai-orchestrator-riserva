import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'workshop_web_language.dart';

class WorkshopWebAccountPage extends StatefulWidget {
  const WorkshopWebAccountPage({super.key, this.client});

  final http.Client? client;

  @override
  State<WorkshopWebAccountPage> createState() => _WorkshopWebAccountPageState();
}

class _WorkshopWebAccountPageState extends State<WorkshopWebAccountPage> {
  String _tr(String source) => WorkshopWebLanguageScope.tr(context, source);

  late final _client = widget.client ?? http.Client();
  late Future<(String, String)> _account = _load();

  Future<(String, String)> _load() async {
    try {
      final response = await _client.get(
        Uri.base.resolve('/api/cantiere/access/status'),
        headers: {'X-Requested-With': 'XMLHttpRequest'},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode == 401) return ('—', 'Sessione scaduta');
      if (response.statusCode != 200) return ('—', 'Stato non disponibile');
      final data = jsonDecode(response.body);
      if (data is! Map || data['ok'] != true) return ('—', 'Stato non disponibile');
      final role = switch (data['role']) {
        'owner' => 'Amministratore',
        'client' => 'Utente invitato',
        'uninvited' => 'Ospite',
        _ => '—',
      };
      return (role, data['canUseStudio'] == true ? 'Accesso attivo' : 'Accesso al Cantiere non attivo');
    } catch (_) {
      return ('—', 'Stato non disponibile');
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_tr('Disconnettersi?')),
        content: Text(_tr('Cloudflare Access chiuderà la sessione anche per le altre applicazioni protette dello stesso account.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(_tr('Annulla'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(_tr('Disconnetti'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final opened = await launchUrl(
        Uri.base.resolve('/cdn-cgi/access/logout'),
        webOnlyWindowName: '_self',
      );
      if (opened) return;
    } catch (_) {
      // The navigation was rejected by the browser.
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_tr('Disconnessione non riuscita. Riprova.'))),
    );
  }

  @override
  void dispose() {
    if (widget.client == null) _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_tr('Account')), actions: [
      IconButton(tooltip: _tr('Aggiorna stato'), icon: const Icon(Icons.refresh),
        onPressed: () => setState(() => _account = _load())),
    ]),
    body: ListView(padding: const EdgeInsets.all(20), children: [
      FutureBuilder<(String, String)>(future: _account, builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        final (role, state) = snapshot.data ?? ('—', 'Stato non disponibile');
        return Column(children: [
          ListTile(title: Text(_tr('Ruolo')), subtitle: Text(_tr(role))),
          ListTile(title: Text(_tr('Stato dell’account')), subtitle: Text(_tr(state))),
        ]);
      }),
      Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
        onPressed: _logout, icon: const Icon(Icons.logout), label: Text(_tr('Disconnetti')),
      )),
    ]),
  );
}
