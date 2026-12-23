import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'workshop_web_language.dart';

/// First owner-only interface for the isolated GitHub AI Coder pilot.
/// No execution API is connected. Drafts never leave this page and are not
/// saved to shared browser storage; only fixed public links can be opened.
class WorkshopWebAiCoderPage extends StatefulWidget {
  const WorkshopWebAiCoderPage({super.key, this.accessClient, this.openLink});

  static const pilotCommand = '/ai correggi la somma in demo/calculator.py';
  static const pilotRepository = 'AIVEXUS-AI-Coder-Pilot';
  static const pilotIssue = 'https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/issues/1';
  static const pilotActions = 'https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/actions';
  static const pilotPr = 'https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/pull/2';

  final http.Client? accessClient;
  final Future<bool> Function(Uri)? openLink;

  @override
  State<WorkshopWebAiCoderPage> createState() => _WorkshopWebAiCoderPageState();
}

// Preference only, never provider entitlement or a model ID.
enum _CoderMode { savings, power }

class _WorkshopWebAiCoderPageState extends State<WorkshopWebAiCoderPage> {
  final _prompt = TextEditingController();
  final _drafts = <({String repository, String prompt, _CoderMode mode})>[];
  _CoderMode _mode = _CoderMode.savings;
  String _repository = WorkshopWebAiCoderPage.pilotRepository;
  late final _client = widget.accessClient ?? http.Client();
  late Future<bool> _ownerAccess = _checkOwner();

  String _tr(String source) => WorkshopWebLanguageScope.tr(context, source);

  String _modeLabel(_CoderMode mode) => switch (mode) {
    _CoderMode.savings => _tr('Risparmio'),
    _CoderMode.power => _tr('Potenza'),
  };

  String _modeDescription(_CoderMode mode) => switch (mode) {
    _CoderMode.savings => _tr('Prima Gemini, Nemotron e altre rotte gratuite verificate. Copilot solo come ultima riserva se la quota e il tetto autorizzato lo consentono.'),
    _CoderMode.power => _tr('Prima Copilot se la quota e il tetto autorizzato lo consentono. Poi Gemini, Nemotron e altre rotte gratuite verificate.'),
  };

  Future<bool> _checkOwner() async {
    try {
      final response = await _client.get(
        Uri.base.resolve('/api/cantiere/access/status'),
        headers: {'X-Requested-With': 'XMLHttpRequest'},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return false;
      final data = jsonDecode(response.body);
      return data is Map && data['ok'] == true && data['role'] == 'owner' &&
          data['canUseStudio'] == true;
    } catch (_) {
      return false;
    }
  }

  void _refreshAccess() {
    setState(() {
      // Do not preserve an earlier owner's draft through a renewed check.
      _drafts.clear();
      _prompt.clear();
      _mode = _CoderMode.savings;
      _ownerAccess = _checkOwner();
    });
  }

  void _saveDraft() {
    final text = _prompt.text.trim();
    if (text.isEmpty || text.length > 2000) return;
    setState(() {
      _drafts.insert(0, (repository: _repository, prompt: text, mode: _mode));
      if (_drafts.length > 10) _drafts.removeLast();
      _prompt.clear();
    });
  }

  Future<void> _copyPilotCommand() async {
    try {
      await Clipboard.setData(const ClipboardData(text: WorkshopWebAiCoderPage.pilotCommand));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Comando del pilot copiato.')),
      ));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Copia non disponibile. Seleziona il comando.')),
      ));
    }
  }

  Future<void> _openPublicLink(String fixedUrl) async {
    // Never use prompt content, user-supplied URLs or an arbitrary repository.
    final uri = Uri.parse(fixedUrl);
    try {
      final opened = await (widget.openLink?.call(uri) ?? launchUrl(
        uri, webOnlyWindowName: '_blank',
      ));
      if (opened) return;
    } catch (_) {
      // The exact approved link is selectable below; no automatic retry.
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr('Apertura non riuscita. Copia il link.')),
    ));
  }

  @override
  void dispose() {
    _prompt.dispose();
    if (widget.accessClient == null) _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('AI Coder')),
    body: SafeArea(child: FutureBuilder<bool>(
      future: _ownerAccess,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.data != true) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_tr('Accesso riservato al proprietario.'), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _refreshAccess, child: Text(_tr('Aggiorna stato'))),
            ]),
          ));
        }
        final pilotSelected = _repository == WorkshopWebAiCoderPage.pilotRepository;
        return Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_tr('Invio automatico non configurato'), style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(_tr('Puoi preparare bozze in questa pagina. Nessun prompt viene inviato e nessun lavoro viene avviato.')),
                  const SizedBox(height: 8),
                  Text(_tr('La modalità è una preferenza per i futuri lavori. Questa pagina non controlla saldo, quota o disponibilità dei modelli. Nessun acquisto o modifica al tetto di spesa.')),
                ],
              ))),
              const SizedBox(height: 16),
              Text(_tr('Modalità preferita'), style: Theme.of(context).textTheme.titleMedium),
              Wrap(spacing: 8, runSpacing: 8, children: [
                ChoiceChip(
                  key: const Key('ai_coder_mode_savings'),
                  label: Text(_modeLabel(_CoderMode.savings)),
                  selected: _mode == _CoderMode.savings,
                  onSelected: (selected) {
                    if (selected) setState(() => _mode = _CoderMode.savings);
                  },
                ),
                ChoiceChip(
                  key: const Key('ai_coder_mode_power'),
                  label: Text(_modeLabel(_CoderMode.power)),
                  selected: _mode == _CoderMode.power,
                  onSelected: (selected) {
                    if (selected) setState(() => _mode = _CoderMode.power);
                  },
                ),
              ]),
              Text(_modeDescription(_mode), key: const Key('ai_coder_mode_description')),
              const SizedBox(height: 8),
              Text(_tr('Se nessuna rotta qualificata è disponibile, il lavoro resta in attesa. Non ancora attivo in questa pagina.')),
              const SizedBox(height: 16),
              Text(_tr('Repository di destinazione'), style: Theme.of(context).textTheme.titleMedium),
              DropdownButton<String>(
                key: const Key('ai_coder_repository'),
                value: _repository,
                isExpanded: true,
                items: [
                  const DropdownMenuItem(
                    value: WorkshopWebAiCoderPage.pilotRepository,
                    child: Text(WorkshopWebAiCoderPage.pilotRepository, overflow: TextOverflow.ellipsis),
                  ),
                  DropdownMenuItem(value: 'other', child: Text(_tr('Altri repository (non collegati)'), overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _repository = value);
                },
              ),
              TextField(
                key: const Key('ai_coder_prompt'),
                controller: _prompt,
                maxLines: 5,
                minLines: 3,
                maxLength: 2000,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: _tr('Richiesta da preparare'), border: const OutlineInputBorder()),
              ),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  key: const Key('ai_coder_prepare_draft'),
                  onPressed: _prompt.text.trim().isEmpty ? null : _saveDraft,
                  icon: const Icon(Icons.edit_note), label: Text(_tr('Salva bozza nella sessione')),
                ),
                FilledButton.icon(
                  key: const Key('ai_coder_submit'), onPressed: null,
                  icon: const Icon(Icons.send_outlined), label: Text(_tr('Invia al sistema')),
                ),
              ]),
              const SizedBox(height: 12),
              Text(_tr('Bozze non inviate (solo questa pagina; non persistenti)'), style: Theme.of(context).textTheme.titleMedium),
              if (_drafts.isEmpty) Text(_tr('Nessuna bozza.')),
              for (var index = 0; index < _drafts.length; index++)
                Card(child: ListTile(
                  title: SelectableText(_drafts[index].prompt),
                  subtitle: Text([_drafts[index].repository == 'other'
                    ? _tr('Altri repository (non collegati)') : _drafts[index].repository,
                    _modeLabel(_drafts[index].mode),
                  ].join(' · ')),
                  trailing: IconButton(
                    tooltip: _tr('Elimina bozza'), icon: const Icon(Icons.delete_outline),
                    onPressed: () => setState(() => _drafts.removeAt(index)),
                  ),
                )),
              if (pilotSelected) ...[
                const Divider(height: 32),
                Text(_tr('Pilot dimostrativo: prova manuale su GitHub'), style: Theme.of(context).textTheme.titleMedium),
                Text(_tr('Il pilot accetta soltanto questo comando esatto. Non incollare altre richieste o dati privati.')),
                Text(_tr('La modalità scelta qui non modifica la prova manuale su GitHub.')),
                Text(_tr('Questa prova è già stata eseguita: controlla Actions e la PR prima di ripeterla.')),
                const SizedBox(height: 8),
                const SelectableText(WorkshopWebAiCoderPage.pilotCommand),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(onPressed: _copyPilotCommand, icon: const Icon(Icons.copy), label: Text(_tr('Copia comando del pilot'))),
                  OutlinedButton.icon(onPressed: () => _openPublicLink(WorkshopWebAiCoderPage.pilotIssue), icon: const Icon(Icons.open_in_new), label: Text(_tr('Apri issue GitHub'))),
                ]),
                const SelectableText(WorkshopWebAiCoderPage.pilotIssue),
                const SizedBox(height: 12),
                Text(_tr('Collaudo storico (23 dicembre 2026): PR #2 in bozza, test completati e revisione CodeRabbit. Non è lo stato in tempo reale.')),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton(onPressed: () => _openPublicLink(WorkshopWebAiCoderPage.pilotActions), child: Text(_tr('Apri Actions per lo stato attuale'))),
                  OutlinedButton(onPressed: () => _openPublicLink(WorkshopWebAiCoderPage.pilotPr), child: Text(_tr('Apri PR #2 e revisione'))),
                ]),
                const SelectableText(WorkshopWebAiCoderPage.pilotActions),
                const SelectableText(WorkshopWebAiCoderPage.pilotPr),
              ],
              const SizedBox(height: 16),
            ],
          ),
        ));
      },
    )),
  );
}
