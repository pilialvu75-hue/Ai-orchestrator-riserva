import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/link.dart';

import 'workshop_web_cad_preview_element_stub.dart'
    if (dart.library.html) 'workshop_web_cad_preview_element_web.dart';
import 'workshop_web_language.dart';

class WorkshopWebCadPreviewPage extends StatefulWidget {
  const WorkshopWebCadPreviewPage({
    super.key,
    required this.projectId,
    required this.description,
    this.title,
    this.startOnOpen = false,
    this.client,
  });

  final String projectId;
  final String description;
  final String? title;
  final bool startOnOpen;
  final http.Client? client;

  @override
  State<WorkshopWebCadPreviewPage> createState() => _WorkshopWebCadPreviewPageState();
}

class _WorkshopWebCadPreviewPageState extends State<WorkshopWebCadPreviewPage> {
  late final _client = widget.client ?? http.Client();
  final _answer = TextEditingController();
  String _answers = '';
  String? _error;
  Map<String, dynamic>? _brief;
  bool _checked = false;
  bool _available = false;
  bool _checking = true;
  bool _busy = false;
  bool _manual = false;
  String? _approvedGeometry;

  String _tr(String text) => WorkshopWebLanguageScope.tr(context, text);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_checked) return;
    _checked = true;
    // The local photo component checks history and resumes pending jobs itself.
    // Avoid spending a natural-language CAD attempt for a photographic draft.
    if (RegExp(r'(?:\b(?:da|dalla|dalle)\s+(?:(?:una|due|tre|quattro|più|piu|alcune|diverse|mie)\s+)?foto(?:grafi[ae])?|\bfrom\s+(?:(?:a|one|multiple|several|my)\s+)?photo(?:graph)?s?|(?:\bdepuis|à partir de)\s+(?:(?:une|des|plusieurs|mes)\s+)?photos?|\bGetty Museum)\b',
        caseSensitive: false).hasMatch(widget.description)) {
      _manual = true;
      _checking = false;
      return;
    }
    if (!kIsWeb && widget.client == null) {
      _checking = false;
      return;
    }
    final locale = WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it';
    _check(locale);
  }

  Future<http.Response> _post(Map<String, Object?> body,
      {Duration timeout = const Duration(seconds: 45)}) async {
    final request = http.Request('POST', Uri.base.resolve('/api/cantiere/cad/job'))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode(body);
    return http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    ).timeout(const Duration(seconds: 10));
  }

  Future<void> _check(String locale) async {
    try {
      if (kIsWeb) {
        final historyUri = Uri.base.resolve('/api/cantiere/cad/revision').replace(queryParameters: {
          'projectId': widget.projectId, 'file': 'history',
        });
        final history = await _client.get(historyUri).timeout(const Duration(seconds: 5));
        if (history.statusCode == 200) {
          final data = jsonDecode(history.body);
          if (data is Map && data['revisions'] is List && (data['revisions'] as List).isNotEmpty) {
            if (mounted) setState(() { _checking = false; _manual = true; });
            return;
          }
        }
      }
      final result = await _post({'action': 'natural_brief_capability'},
          timeout: const Duration(seconds: 5));
      final decoded = result.statusCode == 200 ? jsonDecode(utf8.decode(result.bodyBytes)) : null;
      if (!mounted) return;
      setState(() {
        _checking = false;
        _available = decoded is Map && decoded['enabled'] == true;
      });
      if (_available && widget.startOnOpen) await _plan(locale);
    } catch (_) {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _plan(String locale) async {
    if (!_available || _busy) return;
    final pending = _answer.text.trim();
    if (_brief?['state'] == 'clarify' && pending.isEmpty) return;
    final next = [_answers, pending].where((s) => s.isNotEmpty).join('; ');
    if (next.length > 360) {
      setState(() => _error = 'La risposta è troppo lunga.');
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final response = await _post({
        'action': 'natural_brief',
        'description': widget.description,
        'locale': locale,
        if (next.isNotEmpty) 'followUp': next,
      });
      if (response.statusCode != 200) throw const FormatException('CAD unavailable');
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map || decoded['brief'] is! Map<String, dynamic>) {
        throw const FormatException('Missing CAD brief');
      }
      final brief = decoded['brief'] as Map<String, dynamic>;
      if (brief['state'] == 'clarify' && brief['question'] is! String) {
        throw const FormatException('Missing CAD question');
      }
      if (!mounted) return;
      setState(() {
        _brief = brief;
        _answers = next;
        _answer.clear();
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Studio 3D non ha completato la richiesta.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _answer.dispose();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locale = WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it';
    return Scaffold(
      appBar: AppBar(title: Text(widget.title?.trim().isNotEmpty == true
          ? widget.title! : _tr('Studio Stampa 3D'))),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: WorkshopWebStatusRibbon(status: WorkshopWebRibbonStatus.inTrial),
          ),
          if (_checking)
            const LinearProgressIndicator()
          else if (!_available || _manual)
            Expanded(
              child: !kIsWeb ? const SizedBox.shrink() : HtmlElementView.fromTagName(
                key: ValueKey(locale),
                tagName: 'aivexus-stl-preview',
                onElementCreated: (element) =>
                    setCadPreviewProject(element, widget.projectId, widget.description, locale,
                        approvedGeometry: _approvedGeometry),
              ),
            )
          else
            Expanded(child: _naturalBody(locale)),
        ],
      ),
    );
  }

  Widget _naturalBody(String locale) {
    final brief = _brief;
    final state = brief?['state'];
    final evidence = brief?['phoneDimensions'];
    final fit = brief?['phoneFit'];
    final opening = fit is Map && fit['state'] == 'opening_checked'
        ? fit['openingMm'] : null;
    final rawSource = evidence is Map ? evidence['source'] : null;
    final source = rawSource is String ? Uri.tryParse(rawSource) : null;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(_tr('Cosa vuoi creare?'), style: Theme.of(context).textTheme.titleMedium),
      Text(widget.description),
      const SizedBox(height: 16),
      if (_busy) const LinearProgressIndicator(),
      if (state == 'clarify') ...[
        Text(brief!['question'] as String),
        TextField(
          controller: _answer,
          enabled: !_busy,
          maxLength: 360,
          decoration: InputDecoration(labelText: _tr('La tua risposta')),
          onSubmitted: (_) => _plan(locale),
        ),
      ],
      if (state == 'draft') ...[
        Text(_tr('Bozza proposta. Non è stato generato alcun STL.')),
        if (brief?['assumptions'] case final List<dynamic> assumptions)
          for (final item in assumptions.whereType<String>()) Text(item),
        if (evidence is Map && evidence['width'] is num && evidence['depth'] is num)
          Text('${evidence['width']} × ${evidence['depth']} mm'),
        if (opening is List && opening.length == 2 && opening.every((value) => value is num))
          Text("${_tr('Apertura verificata nel disegno')}: ${opening[0]} × ${opening[1]} mm"),
        if (evidence is Map && opening == null)
          Text(_tr('Misure disponibili, inserimento non verificato.')),
        if (brief?['geometry'] case final String geometry)
          FilledButton(onPressed: _busy ? null : () => setState(() {
            _approvedGeometry = geometry;
            _manual = true;
          }), child: Text(_tr('Approva e genera STL'))),
        if (source != null && source.scheme == 'https' && source.host.isNotEmpty &&
            source.userInfo.isEmpty)
          Link(uri: source, target: LinkTarget.blank, builder: (context, follow) =>
            TextButton(onPressed: follow, child: Text(_tr('Fonte delle misure')))),
      ],
      if (state != null && state != 'draft' && state != 'clarify')
        Text(_tr(brief?['constraint'] == 'phone_slot'
            ? 'Nel disegno non è stato possibile verificare l’apertura del supporto per il telefono.'
            : switch (state) {
                'quota_exhausted' => 'Quota CAD giornaliera esaurita.',
                'budget_unavailable' => 'Contatore CAD non disponibile.',
                'model_unavailable' => 'Modello CAD temporaneamente non disponibile.',
                'constraint_mismatch' => 'La proposta non rispetta le quote richieste.',
                'invalid_plan' => 'Il modello ha restituito una geometria non valida.',
                _ => 'Non è stato possibile preparare una bozza per questa richiesta.',
              })),
      if (_error case final error?) Text(_tr(error)),
      if (state != 'draft')
        FilledButton(onPressed: _busy ? null : () => _plan(locale),
          child: Text(_tr(state == 'clarify' ? 'Rispondi' : 'Prepara proposta'))),
      const SizedBox(height: 8),
      TextButton(onPressed: _busy ? null : () => setState(() => _manual = true),
        child: Text(_tr('Apri strumenti 3D manuali'))),
    ]);
  }
}
