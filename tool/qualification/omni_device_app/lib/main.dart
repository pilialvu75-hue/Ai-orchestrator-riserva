import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'device_worker.dart';
import 'model_assets.dart';

void main() => runApp(const OmniQualificationApp());

class OmniQualificationApp extends StatelessWidget {
  const OmniQualificationApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'AIVEXUS Omni — Qualifica',
    theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal,
        brightness: Brightness.dark), useMaterial3: true),
    home: const QualificationPage(),
  );
}

class QualificationPage extends StatefulWidget {
  const QualificationPage({super.key});
  @override
  State<QualificationPage> createState() => _QualificationPageState();
}

class _QualificationPageState extends State<QualificationPage> {
  static const _memoryChannel = MethodChannel('com.aivexus.omniqualification/memory');
  static const int _minimumHeadroom = 2600 * 1024 * 1024;
  OmniAssetStore? _store;
  bool _busy = false;
  bool _downloading = false;
  bool _testing = false;
  bool _cancelPending = false;
  bool _checkingMemory = false;
  String _status = 'Preparazione…';
  String _report = '';
  double? _progress;
  Map<String, Object?> _memory = {};
  SendPort? _control;
  ReceivePort? _events;
  ReceivePort? _errors;
  ReceivePort? _exit;
  Timer? _monitor;
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<Map<String, Object?>> _readMemory() async {
    final raw = await _memoryChannel.invokeMapMethod<String, Object?>('inspect');
    if (raw == null) throw StateError('Telemetria Android non disponibile');
    return raw;
  }

  Future<void> _initialize() async {
    try {
      final support = await getApplicationSupportDirectory();
      final store = OmniAssetStore(Directory('${support.path}/omni-models'));
      final memory = await _readMemory();
      if (!mounted) return;
      setState(() {
        _store = store;
        _memory = memory;
        _status = store.filesPresent ? 'Modelli presenti; verifica prima del test.'
            : 'Scarica la coppia di modelli verificata.';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Errore: $error');
    }
  }

  int _headroom(Map<String, Object?> data) =>
      ((data['availableBytes'] as num?)?.toInt() ?? 0) -
      ((data['thresholdBytes'] as num?)?.toInt() ?? 0);

  void _line(String text) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _log.add(text);
    });
  }

  Future<void> _download() async {
    final store = _store;
    if (store == null || _busy) return;
    setState(() { _busy = true; _downloading = true; _progress = null; });
    try {
      _line('Verifica e download diretto dei file GGUF…');
      await store.downloadPair((name, received, total) {
        if (!mounted) return;
        setState(() {
          _status = '$name: ${(received / (1024*1024)).toStringAsFixed(0)} MiB';
          _progress = total > 0 ? (received / total).clamp(0, 1).toDouble() : null;
        });
      });
      _line('Modello e proiettore verificati SHA-256. Pronti.');
    } catch (error) {
      _line('Download terminato: $error');
    } finally {
      if (mounted) setState(() { _busy = false; _downloading = false; _progress = null; });
    }
  }

  void _cancel() {
    if (_downloading) _store?.cancel();
    if (_testing) {
      _cancelPending = true;
      _control?.send('cancel');
      _line('Annullamento richiesto; attesa del rilascio nativo.');
    }
  }

  Future<void> _monitorMemory() async {
    if (!_testing || _checkingMemory) return;
    _checkingMemory = true;
    try {
      final memory = await _readMemory();
      if (!mounted || !_testing) return;
      setState(() => _memory = memory);
      if (!_cancelPending && (memory['lowMemory'] == true ||
          _headroom(memory) < 200 * 1024 * 1024)) {
        _line('Pressione RAM Android: arresto prudenziale del test.');
        _cancel();
      }
    } catch (_) {
      if (_testing && !_cancelPending) {
        _line('Telemetria persa: arresto prudenziale.');
        _cancel();
      }
    } finally {
      _checkingMemory = false;
    }
  }

  Future<void> _run() async {
    final store = _store;
    if (store == null || _busy) return;
    setState(() {
      _busy = true; _cancelPending = false; _report = ''; _log.clear();
      _status = 'Verifica integrità dei modelli…';
    });
    try {
      if (!await store.verifyPair()) throw StateError('Modelli mancanti o non verificati.');
      final memory = await _readMemory();
      if (!mounted) return;
      setState(() => _memory = memory);
      if (memory['lowMemory'] == true || _headroom(memory) < _minimumHeadroom) {
        throw StateError('RAM disponibile insufficiente. Chiudi AIVEXUS e le altre app, poi riprova.');
      }
      final prompts = Map<String, String>.from(
          jsonDecode(await rootBundle.loadString('assets/prompts.json')) as Map);
      if (!mounted) return;
      _events = ReceivePort();
      _errors = ReceivePort();
      _exit = ReceivePort();
      final events = _events!;
      _errors!.listen((message) {
        if (!_testing) return;
        _finishError('Worker isolato: $message');
      });
      _exit!.listen((_) {
        // onExit and the report arrive over different ports. Allow the
        // report event to be consumed before declaring unexpected exit.
        unawaited(Future<void>.delayed(const Duration(milliseconds: 300), () {
          if (_testing && identical(_events, events)) {
            _finishError('Worker terminato senza rapporto.');
          }
        }));
      });
      events.listen((dynamic raw) {
        if (raw is! Map || !mounted || !_testing) return;
        switch (raw['type']) {
          case 'control':
            _control = raw['port'] as SendPort;
            if (_cancelPending) _control!.send('cancel');
            break;
          case 'line':
            _line(raw['message'].toString());
            break;
          case 'done':
            final result = Map<String, Object?>.from(raw['report'] as Map);
            result['system_memory_after'] = _memory;
            final encoded = const JsonEncoder.withIndent('  ').convert(result);
            setState(() {
              _report = encoded;
              _status = 'Test terminato: ${result['passed']}/${result['total']} controlli.';
              _testing = false; _busy = false;
            });
            _closeWorkerPorts();
            unawaited(File('${store.directory.path}/last-report.json')
                .writeAsString(encoded).then<void>((_) {}, onError: (Object _) {}));
            break;
        }
      });
      setState(() { _testing = true; _status = 'Avvio test CPU ARM64…'; });
      _monitor = Timer.periodic(const Duration(seconds: 2), (_) => unawaited(_monitorMemory()));
      await Isolate.spawn(runOmniDeviceTest, <String, Object?>{
        'out': events.sendPort, 'model': store.modelPath,
        'projector': store.projectorPath, 'prompts': prompts, 'memory': memory,
      }, onError: _errors!.sendPort, onExit: _exit!.sendPort, errorsAreFatal: true);
    } catch (error) {
      _finishError(error.toString());
    }
  }

  void _finishError(String message) {
    _closeWorkerPorts();
    if (!mounted) return;
    setState(() { _testing = false; _busy = false; _status = 'Errore: $message'; });
  }

  void _closeWorkerPorts() {
    _monitor?.cancel(); _monitor = null;
    _events?.close(); _events = null;
    _errors?.close(); _errors = null;
    _exit?.close(); _exit = null;
    _control = null;
  }

  Future<void> _remove() async {
    if (_busy || _store == null) return;
    final confirmed = await showDialog<bool>(context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminare i due GGUF?'),
        content: const Text('Rimuove solo i modelli privati di questa app di qualifica.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Elimina')),
        ],
      ));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _store!.removePair();
      _line('Modelli rimossi.');
    } catch (error) {
      _line('Errore: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _store?.cancel();
    _control?.send('cancel');
    _closeWorkerPorts();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    return Scaffold(
      appBar: AppBar(title: const Text('AIVEXUS Omni • Qualifica')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('LFM3-Omni-2B · Q4_K_M · CPU ARM64',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
        const SizedBox(height: 8),
        const Text('App di test separata: non modifica AIVEXUS, HYBRID o la voce Android. I pesi vengono scaricati solo su richiesta, direttamente da LiquidAI/Hugging Face (LFM Open License). Circa 1,4 GB.'),
        const SizedBox(height: 12),
        Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Margine RAM Android: ${(_headroom(_memory)/(1024*1024)).toStringAsFixed(0)} MiB'),
            const Text('Per partire servono almeno 2600 MiB oltre la soglia Android.'),
            const SizedBox(height: 8),
            Text(_status),
            if (_busy) ...[const SizedBox(height: 8), LinearProgressIndicator(value: _progress)],
          ],
        ))),
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: _busy || store == null ? null : _download,
          icon: const Icon(Icons.download), label: const Text('Scarica / verifica modelli')),
        FilledButton.icon(onPressed: _busy || store == null || !store.filesPresent ? null : _run,
          icon: const Icon(Icons.play_arrow), label: const Text('Esegui test sul telefono')),
        if (_busy) OutlinedButton(onPressed: _downloading || _testing ? _cancel : null,
          child: const Text('Annulla')),
        OutlinedButton(onPressed: _busy || store == null ? null : _remove,
          child: const Text('Elimina modelli scaricati')),
        if (_log.isNotEmpty) ...[
          const Divider(), const Text('Esecuzione'), ..._log.map(Text.new),
        ],
        if (_report.isNotEmpty) ...[
          const Divider(),
          FilledButton.icon(onPressed: () async {
            await Clipboard.setData(ClipboardData(text: _report));
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Rapporto copiato')));
          }, icon: const Icon(Icons.copy), label: const Text('Copia rapporto JSON')),
          SelectableText(_report),
        ],
      ]),
    );
  }
}
