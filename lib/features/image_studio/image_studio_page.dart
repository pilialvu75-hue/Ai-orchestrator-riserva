import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_style.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_local_runtime.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_setup.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_cloudflare.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';

enum _ImageMode { local, hybrid, cloud }

class ImageStudioPage extends StatefulWidget {
  const ImageStudioPage({super.key});

  @override
  State<ImageStudioPage> createState() => _ImageStudioPageState();
}

class _ImageStudioPageState extends State<ImageStudioPage> {
  final _localOrigin = TextEditingController(text: 'http://127.0.0.1:1234');
  final _cloudOrigin = TextEditingController();
  final _cfAccount = TextEditingController();
  final _cfToken = TextEditingController();
  final _secure = const FlutterSecureStorage();
  static const _cfKey = 'aivexus.image_studio.cloudflare.v1';
  bool _useCloudflare = true;
  bool _preferCloud = true;
  final _prompt = TextEditingController();
  final _negative = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _apiToken = TextEditingController();
  final _localToken = TextEditingController();
  Uint8List? _source;
  Uint8List? _original;
  ImageStudioStyle _style = ImageStudioStyle.photographic;
  Uint8List? _mask;
  Uint8List? _output;
  ImageStudioEngine? _active;
  ImageStudioCloudflare? _activeCloudflare;
  ImageStudioLocalRuntime? _activeLocal;
  ImageStudioSetup? _setup;
  double? _setupProgress;
  String? _setupPhase;
  String? _setupNotice;
  String? _executable;
  String? _cpuExecutable;
  String? _model;
  bool _directLocal = ImageStudioLocalRuntime.supported;
  _ImageMode _mode = _ImageMode.hybrid;
  bool _busy = false;
  int _width = 512;
  int _height = 512;
  double _strength = ImageStudioPhotoProfile.defaultEditStrength;
  String? _error;
  bool _outputIsRaster = false;
  ImageStudioRasterOperation _rasterOperation = ImageStudioRasterOperation.brighten;

  String t(String it, String en, String fr, String es) {
    return switch (Localizations.localeOf(context).languageCode) {
      'it' => it,
      'fr' => fr,
      'es' => es,
      _ => en,
    };
  }

  String _styleLabel(ImageStudioStyle style) => switch (style) {
    ImageStudioStyle.photographic => t('Fotografia', 'Photograph', 'Photo', 'Fotografía'),
    ImageStudioStyle.free => t('Libero', 'Free', 'Libre', 'Libre'),
    ImageStudioStyle.photoToCartoon => t('Foto → cartoon', 'Photo → cartoon', 'Photo → dessin', 'Foto → dibujo'),
    ImageStudioStyle.illustrationToPhoto => t('Disegno → foto', 'Illustration → photo', 'Dessin → photo', 'Dibujo → foto'),
    ImageStudioStyle.gameCharacter => t('Personaggio gioco', 'Game character', 'Personnage de jeu', 'Personaje de juego'),
    ImageStudioStyle.spriteSheet => t('Tavola sprite', 'Sprite sheet', 'Planche sprites', 'Hoja de sprites'),
    ImageStudioStyle.conceptArt => 'Concept art',
    ImageStudioStyle.icon => t('Icona', 'Icon', 'Icône', 'Icono'),
  };

  @override
  void initState() {
    super.initState();
    ImageStudioRaster.registerLicense();
    unawaited(_restoreInstallation());
    unawaited(_restoreCloud());
  }

  Future<void> _restoreCloud() async {
    try {
      final raw = await _secure.read(key: _cfKey);
      if (!mounted || raw == null || _busy ||
          _cfAccount.text.isNotEmpty || _cfToken.text.isNotEmpty) return;
      final data = jsonDecode(raw) as Map;
      final account = data['account'];
      final token = data['token'];
      if (account is String && token is String) {
        ImageStudioCloudflare.endpoint(account);
        setState(() {
          _cfAccount.text = account;
          _cfToken.text = token;
        });
      }
    } catch (_) {
      // Secure storage may be unavailable on older OS versions.
    }
  }

  Future<void> _storeCloud({bool clear = false}) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (clear) {
        await _secure.delete(key: _cfKey);
        if (mounted) setState(() {
          _cfAccount.clear();
          _cfToken.clear();
        });
      } else {
        ImageStudioCloudflare.endpoint(_cfAccount.text);
        if (_cfToken.text.trim().isEmpty) {
          throw const FormatException('Cloudflare token required');
        }
        await _secure.write(key: _cfKey, value: jsonEncode({
          'account': _cfAccount.text.trim(),
          'token': _cfToken.text.trim(),
        }));
      }
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(clear
          ? t('Credenziali eliminate', 'Credentials removed', 'Identifiants supprimés', 'Credenciales eliminadas')
          : t('Credenziali salvate in modo protetto', 'Credentials stored securely', 'Identifiants stockés de façon sécurisée', 'Credenciales guardadas de forma segura')),
      ));
    } catch (e) {
      if (mounted) setState(() => _error = e is FormatException ? e.message
          : t('Archivio protetto non disponibile', 'Secure storage unavailable',
              'Stockage sécurisé indisponible', 'Almacenamiento seguro no disponible'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreInstallation() async {
    if (!ImageStudioSetup.supported) return;
    final setup = ImageStudioSetup();
    try {
      final installed = await setup.discover();
      if (!mounted || installed == null || _busy) return;
      setState(() {
        _executable ??= installed.executable;
        _cpuExecutable = installed.cpuExecutable;
        _model ??= installed.model;
      });
    } catch (_) {
      // Setup remains available if app support storage is unavailable.
    } finally {
      setup.close();
    }
  }

  Future<void> _install({bool cuda = false}) async {
    if (_busy || !ImageStudioSetup.supported) return;
    setState(() { _busy = true; _error = null; });
    final setup = ImageStudioSetup();
    _setup = setup;
    _setupNotice = null;
    try {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(t('Installa motore locale', 'Install local engine',
              'Installer le moteur local', 'Instalar motor local')),
          content: Text(cuda ? t(
              'Installa CUDA 12 (circa 428 MB aggiuntivi). Se il modello è già presente, viene riutilizzato. Riserva almeno 5 GB liberi per la prima installazione completa.',
              'Install CUDA 12 (about 428 MB additional download). An existing managed model is reused. Reserve at least 5 GB for a complete first installation.',
              'Installe CUDA 12 (environ 428 Mo supplémentaires). Le modèle existant est réutilisé. Prévoyez 5 Go libres pour la première installation complète.',
              'Instala CUDA 12 (unos 428 MB adicionales). Reutiliza el modelo existente. Reserva 5 GB libres para la primera instalación completa.') : t(
              'Scarica circa 2,2 GB da GitHub e Hugging Face (CPU e GPU Vulkan se rilevata). Richiede almeno 3 GB liberi e connessione solo per la prima installazione. Licenza modello CreativeML Open RAIL-M. Nessun costo automatico.',
              'Downloads about 2.2 GB from GitHub and Hugging Face (CPU and Vulkan when detected). At least 3 GB free disk space and internet are needed for initial setup only. Model license: CreativeML Open RAIL-M. No automatic charge.',
              'Télécharge environ 2,2 Go depuis GitHub et Hugging Face (CPU et Vulkan si détecté). Au moins 3 Go libres et Internet requis à la première installation. Licence CreativeML Open RAIL-M. Aucun coût automatique.',
              'Descarga unos 2,2 GB de GitHub y Hugging Face (CPU y Vulkan si se detecta). Al menos 3 GB libres e Internet solo para la instalación inicial. Licencia CreativeML Open RAIL-M. Sin cobro automático.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false),
                child: Text(t('Annulla', 'Cancel', 'Annuler', 'Cancelar'))),
            FilledButton(onPressed: () => Navigator.pop(context, true),
                child: Text(t('Scarica', 'Download', 'Télécharger', 'Descargar'))),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
      void onProgress(String phase, int received, int? total) {
        if (!mounted) return;
        if (phase == 'gpu-fallback') {
          setState(() => _setupNotice = t('Vulkan non disponibile: installazione CPU mantenuta.', 'Vulkan unavailable: continuing with CPU setup.', 'Vulkan indisponible : installation CPU maintenue.', 'Vulkan no disponible: continúa la instalación CPU.'));
          return;
        }
        final progress = total == null || total <= 0 ? null
            : (received / total).clamp(0.0, 1.0).toDouble();
        if (_setupPhase == phase && progress != null &&
            _setupProgress != null && progress - _setupProgress! < 0.01 &&
            progress < 1) return;
        setState(() { _setupPhase = phase; _setupProgress = progress; });
      }
      var installed = await setup.install(onProgress, preferGpu: !cuda);
      if (!mounted) return;
      setState(() {
        _executable = installed.executable;
        _cpuExecutable = installed.cpuExecutable;
        _model = installed.model;
        _directLocal = true;
      });
      if (cuda) installed = await setup.installCuda(onProgress);
      if (!mounted) return;
      setState(() {
        _executable = installed.executable;
        _cpuExecutable = installed.cpuExecutable;
        _model = installed.model;
        _directLocal = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is FormatException ? e.message
          : e is StateError ? e.message.toString()
          : e is FileSystemException ? '${t('Errore di accesso al disco', 'Disk access error', 'Erreur d’accès au disque', 'Error de acceso al disco')} (${e.osError?.errorCode ?? 0})'
          : e is SocketException ? '${t('Errore di rete', 'Network error', 'Erreur réseau', 'Error de red')} (${e.osError?.errorCode ?? 0})'
          : e is TimeoutException ? t('Download scaduto', 'Download timed out', 'Délai de téléchargement dépassé', 'Descarga agotada')
          : e is HandshakeException ? t('Connessione TLS non riuscita', 'TLS connection failed', 'Échec de connexion TLS', 'Error de conexión TLS')
          : t('Installazione non riuscita. Controlla rete e spazio libero.',
              'Setup failed. Check network and disk space.',
              'Installation échouée. Vérifiez le réseau et l’espace disque.',
              'Error de instalación. Comprueba red y espacio libre.'));
    } finally {
      setup.close();
      _setup = null;
      if (mounted) setState(() {
        _busy = false; _setupPhase = null; _setupProgress = null;
      });
    }
  }

  @override
  void dispose() {
    _setup?.close();
    _activeCloudflare?.close();
    _active?.close();
    _activeLocal?.close();
    for (final c in [_localOrigin, _cloudOrigin, _prompt, _negative, _user, _password, _apiToken, _localToken, _cfAccount, _cfToken]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick({bool mask = false}) async {
    setState(() { _busy = true; _error = null; });
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.image);
      if (result == null || !mounted) return;
      final selected = result.files.single;
      final path = selected.path;
      if (path == null) throw StateError('File path unavailable');
      if (selected.size > ImageStudioEngine.maxImageBytes) {
        throw const FormatException('Image exceeds memory budget');
      }
      final bytes = await File(path).readAsBytes();
      ImageStudioEngine.extension(bytes);
      if (!mounted) return;
      setState(() {
        if (mask) {
          _mask = bytes;
        } else {
          _source = bytes;
          _original = bytes;
          _output = null;
          _mask = null;
          _strength = _style.editStrength;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is FormatException
          ? e.message : t('Impossibile aprire il file', 'Unable to open file',
              'Impossible d’ouvrir le fichier', 'No se pudo abrir el archivo'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickRuntime({required bool model}) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      final result = await FilePicker.platform.pickFiles(
        type: model ? FileType.custom : FileType.any,
        allowedExtensions: model ? ['safetensors', 'gguf'] : null,
      );
      if (!mounted || result == null) return;
      final selected = result.files.single.path;
      if (selected == null) throw StateError('File path unavailable');
      setState(() {
        if (model) {
          _model = selected;
        } else {
          _executable = selected;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = t('Impossibile selezionare il file',
          'Unable to select file', 'Impossible de sélectionner le fichier',
          'No se pudo seleccionar el archivo'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmCloud(Uri uri) async {
    return await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('CLOUD'),
        content: Text('${t(
          'Inviare descrizione ed eventuali immagini al server? Il provider può applicare costi.',
          'Send the description and any images to the server? Provider charges may apply.',
          'Envoyer la description et les images au serveur ? Le fournisseur peut facturer.',
          '¿Enviar la descripción y las imágenes al servidor? El proveedor puede cobrar.'
        )}\n${uri.origin}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: Text(t('Annulla', 'Cancel', 'Annuler', 'Cancelar'))),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            child: Text(t('Invia', 'Send', 'Envoyer', 'Enviar'))),
        ],
      ),
    ) ?? false;
  }

  Future<Uint8List?> _request({required bool local}) async {
    if (!local && _useCloudflare) {
      if (_mask != null) {
        throw StateError(t('FLUX.2 non supporta la maschera: usa LOCAL o SDAPI.',
          'FLUX.2 does not support masks: use LOCAL or SDAPI.',
          'FLUX.2 ne prend pas en charge les masques : utilisez LOCAL ou SDAPI.',
          'FLUX.2 no admite máscaras: usa LOCAL o SDAPI.'));
      }
      final uri = ImageStudioCloudflare.endpoint(_cfAccount.text);
      if (_cfToken.text.trim().isEmpty) {
        throw const FormatException('Cloudflare token required');
      }
      if (!await _confirmCloud(uri) || !mounted) return null;
      final engine = ImageStudioCloudflare();
      _activeCloudflare = engine;
      try {
        final styled = _style.apply(_prompt.text);
        final prompt = _style.photographicQuality
            ? ImageStudioPhotoProfile.positive(styled, editing: _source != null)
            : styled;
        return await engine.generate(
          accountId: _cfAccount.text, token: _cfToken.text, prompt: prompt,
          width: _width, height: _height, source: _source,
        );
      } finally {
        engine.close();
        _activeCloudflare = null;
      }
    }
    if (local && _directLocal && ImageStudioLocalRuntime.supported) {
      final executable = _executable;
      final model = _model;
      if (executable == null || model == null) {
        throw StateError(t('Seleziona runtime e modello locale',
            'Select local runtime and model', 'Sélectionnez le moteur et le modèle',
            'Selecciona el motor y el modelo local'));
      }
      final runtime = ImageStudioLocalRuntime();
      _activeLocal = runtime;
      try {
        return await runtime.generate(
          executable: executable, model: model,
          prompt: _style.apply(_prompt.text), negativePrompt: _negative.text,
          photographic: _style.photographicQuality,
          width: _width, height: _height, strength: _strength,
          source: _source, mask: _mask,
        );
      } finally {
        runtime.close();
        _activeLocal = null;
      }
    }
    final origin = (local ? _localOrigin : _cloudOrigin).text;
    final uri = ImageStudioEngine.endpoint(origin, local: local, edit: _source != null);
    if (!local && !await _confirmCloud(uri)) return null;
    if (!mounted) return null;
    final engine = ImageStudioEngine();
    _active = engine;
    try {
      return await engine.generate(
        origin: origin, local: local, prompt: _style.apply(_prompt.text),
        negativePrompt: _negative.text, photographic: _style.photographicQuality,
        source: _source, mask: _mask,
        width: _width, height: _height, strength: _strength,
        username: local ? '' : _user.text,
        password: local ? '' : _password.text,
        apiToken: local ? _localToken.text : _apiToken.text,
      );
    } finally {
      engine.close();
      _active = null;
    }
  }

  Uri? _configuredCloud() {
    try {
      if (_useCloudflare) {
        if (_cfToken.text.trim().isEmpty || _mask != null ||
            _width > 1920 || _height > 1920) return null;
        return ImageStudioCloudflare.endpoint(_cfAccount.text);
      }
      return ImageStudioEngine.endpoint(_cloudOrigin.text, local: false, edit: _source != null);
    } on FormatException {
      return null;
    }
  }

  Future<bool> _reachable(Uri uri) async {
    Socket? socket;
    try {
      socket = await Socket.connect(uri.host, uri.port,
          timeout: const Duration(seconds: 3));
      return true;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  String _rasterLabel(ImageStudioRasterOperation op) => switch (op) {
    ImageStudioRasterOperation.rotateRight => t('Ruota a destra', 'Rotate right', 'Rotation droite', 'Girar derecha'),
    ImageStudioRasterOperation.rotateLeft => t('Ruota a sinistra', 'Rotate left', 'Rotation gauche', 'Girar izquierda'),
    ImageStudioRasterOperation.mirror => t('Specchia', 'Mirror', 'Miroir', 'Reflejar'),
    ImageStudioRasterOperation.resize => t('Riduci dimensioni', 'Resize smaller', 'Réduire', 'Reducir tamaño'),
    ImageStudioRasterOperation.brighten => t('Aumenta esposizione', 'Increase exposure', 'Augmenter exposition', 'Aumentar exposición'),
    ImageStudioRasterOperation.darken => t('Riduci esposizione', 'Decrease exposure', 'Réduire exposition', 'Reducir exposición'),
  };

  Future<void> _runRaster() async {
    final source = _source;
    if (_busy || source == null) return;
    setState(() { _busy = true; _error = null; });
    try {
      final result = await ImageStudioRaster.apply(source, _rasterOperation,
          maxSide: _width);
      if (!mounted) return;
      setState(() {
        _output = result;
        _outputIsRaster = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is FormatException ? e.message
          : t('Elaborazione grafica non riuscita', 'Raster edit failed',
              'Échec de la retouche', 'Error de edición gráfica'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run() async {
    if (_busy) return;
    if (_prompt.text.trim().isEmpty) {
      setState(() => _error = t('Inserisci una descrizione', 'Enter a description',
          'Saisissez une description', 'Introduce una descripción'));
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      Uint8List? output;
      final cloud = _mode == _ImageMode.hybrid ? _configuredCloud() : null;
      final localConfigured = !_directLocal ||
          (_executable != null && _model != null);
      if (_mode == _ImageMode.cloud) {
        output = await _request(local: false);
      } else if (_mode == _ImageMode.hybrid && cloud != null &&
          (_preferCloud || !localConfigured) && await _reachable(cloud)) {
        if (!mounted) return;
        // A denied transfer may use the local runtime, but a provider
        // rejection or failure after dispatch is not silently retried.
        output = await _request(local: false);
        if (output == null && localConfigured && mounted) {
          output = await _request(local: true);
        }
      } else {
        if (!mounted) return;
        try {
          output = await _request(local: true);
        } catch (e) {
          if (_mode != _ImageMode.hybrid || cloud == null ||
              (e is! http.ClientException && e is! SocketException) ||
              !mounted || !await _reachable(cloud)) {
            rethrow;
          }
          if (!mounted) return;
          output = await _request(local: false);
        }
      }
      if (!mounted || output == null) return;
      setState(() { _output = output; _outputIsRaster = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is FormatException ? e.message
          : e is StateError ? e.message.toString()
          : t('Server non raggiungibile o richiesta scaduta.',
              'Server unavailable or request timed out.',
              'Serveur indisponible ou délai dépassé.',
              'Servidor no disponible o tiempo agotado.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final bytes = _output;
    if (bytes == null || _busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      final ext = ImageStudioEngine.extension(bytes);
      final name = 'aivexus_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final mobile = Platform.isAndroid || Platform.isIOS;
      final path = await FilePicker.platform.saveFile(
        fileName: name,
        type: FileType.custom,
        allowedExtensions: [ext],
        bytes: mobile ? bytes : null,
      );
      if (path != null && !mobile) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (path != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          t('Immagine salvata', 'Image saved', 'Image enregistrée', 'Imagen guardada'))));
      }
    } catch (_) {
      if (mounted) setState(() => _error = t('Salvataggio non riuscito',
          'Save failed', 'Échec de l’enregistrement', 'Error al guardar'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _dimension(int value, ValueChanged<int?> onChanged, String label) {
    return Expanded(child: DropdownButtonFormField<int>(
      value: value,
      decoration: InputDecoration(labelText: label),
      items: [256, 384, 512, 640, 768, 896, 1024, 1536, 2048]
          .map((n) => DropdownMenuItem(value: n, child: Text('$n'))).toList(),
      onChanged: _busy ? null : onChanged,
    ));
  }

  Widget _preview(Uint8List bytes) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 420),
    child: Image.memory(bytes, fit: BoxFit.contain, cacheWidth: 1024,
      errorBuilder: (_, __, ___) => const Text('Invalid image')),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('AIVEXUS Image Studio • Beta')),
    body: SafeArea(child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SegmentedButton<_ImageMode>(
          segments: const [
            ButtonSegment(value: _ImageMode.local, label: Text('LOCAL')),
            ButtonSegment(value: _ImageMode.hybrid, label: Text('HYBRID')),
            ButtonSegment(value: _ImageMode.cloud, label: Text('CLOUD')),
          ],
          selected: {_mode},
          onSelectionChanged: _busy ? null : (v) => setState(() => _mode = v.single),
        ),
        const SizedBox(height: 12),
        if (_mode != _ImageMode.cloud) ...[
          if (ImageStudioLocalRuntime.supported) SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Motore locale diretto', 'Direct local runtime',
                'Moteur local direct', 'Motor local directo')),
            value: _directLocal,
            onChanged: _busy ? null : (v) => setState(() => _directLocal = v),
          ),
          if (_directLocal && ImageStudioLocalRuntime.supported) ...[
            if (ImageStudioSetup.supported)
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _install(),
                icon: const Icon(Icons.download),
                label: Text(t('Installa motore e modello (auto)',
                    'Install engine and model (auto)',
                    'Installer moteur et modèle (auto)',
                    'Instalar motor y modelo (auto)')),
              ),
            if (ImageStudioSetup.cudaDriverAvailable)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _install(cuda: true),
                icon: const Icon(Icons.speed),
                label: Text(t('Installa accelerazione CUDA 12', 'Install CUDA 12 acceleration', 'Installer CUDA 12', 'Instalar CUDA 12')),
              ),
            if (_setupNotice != null) Text(_setupNotice!),
            if (_setupPhase != null) ...[
              Text(switch (_setupPhase) {
                'runtime' => t('Scaricamento motore', 'Downloading engine', 'Téléchargement moteur', 'Descargando motor'),
                'cuda' => t('Scaricamento CUDA', 'Downloading CUDA', 'Téléchargement CUDA', 'Descargando CUDA'),
                'gpu' => t('Scaricamento motore GPU', 'Downloading GPU engine', 'Téléchargement moteur GPU', 'Descargando motor GPU'),
                'extract' => t('Estrazione motore', 'Extracting engine', 'Extraction moteur', 'Extrayendo motor'),
                _ => t('Scaricamento modello', 'Downloading model', 'Téléchargement modèle', 'Descargando modelo'),
              }),
              LinearProgressIndicator(value: _setupProgress),
              TextButton(onPressed: () => _setup?.close(),
                child: Text(t('Annulla', 'Cancel', 'Annuler', 'Cancelar'))),
            ],
            Text(t('Seleziona sd-cli ufficiale e un modello completo compatibile. Nessun server da avviare.',
                'Select trusted upstream sd-cli and a compatible full model. No server to start.',
                'Sélectionnez sd-cli officiel et un modèle complet compatible. Aucun serveur à lancer.',
                'Selecciona sd-cli oficial y un modelo completo compatible. Sin servidor.')),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _pickRuntime(model: false),
              icon: const Icon(Icons.memory),
              label: Text(t('Seleziona runtime', 'Select runtime', 'Choisir le moteur', 'Seleccionar motor')),
            ),
            if (_executable != null) Text(_executable!, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (_cpuExecutable != null && _executable != _cpuExecutable)
              TextButton(onPressed: _busy ? null : () => setState(() {
                _executable = _cpuExecutable;
              }), child: Text(t('Usa CPU di riserva', 'Use CPU fallback',
                'Utiliser CPU de secours', 'Usar CPU de reserva'))),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _pickRuntime(model: true),
              icon: const Icon(Icons.folder_open),
              label: Text(t('Seleziona modello', 'Select model', 'Choisir le modèle', 'Seleccionar modelo')),
            ),
            if (_model != null) Text(_model!, maxLines: 2, overflow: TextOverflow.ellipsis),
          ] else ...[
          Text(t(
            'Avvia un server Stable Diffusion compatibile sul dispositivo (modelli non inclusi).',
            'Start a compatible Stable Diffusion server on this device (models not bundled).',
            'Démarrez un serveur Stable Diffusion compatible sur cet appareil (modèles non inclus).',
            'Inicia un servidor Stable Diffusion compatible en este dispositivo (modelos no incluidos).'
          )),
          TextField(controller: _localOrigin, enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'LOCAL server URL')),
          TextField(controller: _localToken, enabled: !_busy, obscureText: true,
            decoration: const InputDecoration(labelText: 'LOCAL API token (optional)')),
          ],
        ],
        if (_mode != _ImageMode.local) ...[
          if (_mode == _ImageMode.hybrid) SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Preferisci CLOUD quando disponibile',
                'Prefer CLOUD when available', 'Préférer CLOUD si disponible',
                'Preferir CLOUD si está disponible')),
            subtitle: Text(t('Senza rete usa LOCAL; conferma prima di inviare.',
                'Offline uses LOCAL; confirm before sending.',
                'Hors ligne utilise LOCAL ; confirmez avant l’envoi.',
                'Sin red usa LOCAL; confirma antes de enviar.')),
            value: _preferCloud,
            onChanged: _busy ? null : (v) => setState(() => _preferCloud = v),
          ),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Cloudflare FLUX.2')),
              ButtonSegment(value: false, label: Text('SDAPI')),
            ],
            selected: {_useCloudflare},
            onSelectionChanged: _busy ? null : (v) => setState(() => _useCloudflare = v.single),
          ),
          if (_useCloudflare) ...[
            Text(t('Account Workers AI. Quota e costi dipendono dal piano; nessun invio automatico.',
                'Workers AI account. Quota and charges depend on your plan; no automatic uploads.',
                'Compte Workers AI. Quota et coûts selon le forfait ; aucun envoi automatique.',
                'Cuenta Workers AI. Cuota y costes según el plan; sin envíos automáticos.')),
            TextField(controller: _cfAccount, enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Cloudflare Account ID')),
            TextField(controller: _cfToken, enabled: !_busy, obscureText: true,
              decoration: const InputDecoration(labelText: 'Workers AI API token')),
            Wrap(spacing: 8, children: [
              OutlinedButton(onPressed: _busy ? null : () => _storeCloud(),
                child: Text(t('Salva credenziali', 'Save credentials', 'Enregistrer', 'Guardar credenciales'))),
              OutlinedButton(onPressed: _busy ? null : () => _storeCloud(clear: true),
                child: Text(t('Dimentica credenziali', 'Forget credentials', 'Oublier', 'Olvidar credenciales'))),
            ]),
            Text(t('FLUX.2 usa immagini di riferimento ridotte e non supporta maschere, intensità o prompt negativo dedicato.',
                'FLUX.2 uses resized reference images and does not support masks, edit strength or a separate negative prompt.',
                'FLUX.2 redimensionne les références et ne prend pas en charge masques, intensité ni prompt négatif séparé.',
                'FLUX.2 reduce las referencias y no admite máscaras, intensidad ni prompt negativo separado.')),
          ] else ...[
          Text(t(
            'Server SDAPI HTTPS scelto da te. Nessun invio o costo automatico.',
            'Your chosen HTTPS SDAPI server. No automatic uploads or charges.',
            'Serveur SDAPI HTTPS de votre choix. Aucun envoi ni coût automatique.',
            'Servidor SDAPI HTTPS elegido por ti. Sin envíos ni costes automáticos.'
          )),
          TextField(controller: _cloudOrigin, enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'CLOUD server URL')),
          TextField(controller: _user, enabled: !_busy,
            decoration: const InputDecoration(labelText: 'Username (optional)')),
          TextField(controller: _password, enabled: !_busy, obscureText: true,
            decoration: const InputDecoration(labelText: 'Password (optional)')),
          TextField(controller: _apiToken, enabled: !_busy, obscureText: true,
            decoration: const InputDecoration(labelText: 'Bearer API token (optional)')),
          ],
        ],
        const SizedBox(height: 16),
        TextField(controller: _prompt, enabled: !_busy, minLines: 3, maxLines: 8,
          decoration: InputDecoration(border: const OutlineInputBorder(),
            labelText: t('Descrizione', 'Description', 'Description', 'Descripción'))),
        DropdownButtonFormField<ImageStudioStyle>(
          value: _style,
          isExpanded: true,
          decoration: InputDecoration(labelText: t('Stile', 'Style', 'Style', 'Estilo')),
          items: ImageStudioStyle.values.map((style) =>
            DropdownMenuItem(value: style, child: Text(_styleLabel(style)))).toList(),
          onChanged: _busy ? null : (value) => setState(() {
            _style = value!;
            _strength = _style.editStrength;
          }),
        ),
        Text(t('I preset sono facoltativi. Per qualsiasi altro stile scegli Libero.',
          'Presets are optional. Choose Free for any other style.',
          'Les préréglages sont facultatifs. Choisissez Libre pour tout autre style.',
          'Los ajustes son opcionales. Elige Libre para cualquier otro estilo.')),
        TextField(controller: _negative, enabled: !_busy,
          decoration: InputDecoration(labelText: t('Da evitare (facoltativo)',
              'Negative prompt (optional)', 'À éviter (facultatif)', 'Evitar (opcional)'))),
        Row(children: [
          _dimension(_width, (v) => setState(() => _width = v!), 'Width'),
          const SizedBox(width: 12),
          _dimension(_height, (v) => setState(() => _height = v!), 'Height'),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: _busy ? null : () => _pick(),
            icon: const Icon(Icons.image_outlined),
            label: Text(t('Carica foto', 'Load image', 'Charger une image', 'Cargar imagen'))),
          if (_source != null) OutlinedButton(
            onPressed: _busy ? null : () => setState(() { _source = null; _mask = null; _original = null; }),
            child: Text(t('Rimuovi foto', 'Remove image', 'Retirer image', 'Quitar imagen'))),
          if (_source != null) OutlinedButton(
            onPressed: _busy ? null : () => _pick(mask: true),
            child: Text(t('Carica maschera', 'Load mask', 'Charger un masque', 'Cargar máscara'))),
          if (_mask != null) OutlinedButton(
            onPressed: _busy ? null : () => setState(() => _mask = null),
            child: Text(t('Rimuovi maschera', 'Remove mask', 'Retirer masque', 'Quitar máscara'))),
        ]),
        if (_source != null) ...[
          Text(t('Immagine di riferimento', 'Reference image',
              'Image de référence', 'Imagen de referencia')),
          _preview(_source!),
          Text(t('Ritocco locale senza modello', 'Local edits without a model', 'Retouche locale sans modèle', 'Edición local sin modelo')),
          DropdownButtonFormField<ImageStudioRasterOperation>(
            value: _rasterOperation,
            isExpanded: true,
            items: ImageStudioRasterOperation.values.map((op) => DropdownMenuItem(
              value: op, child: Text(_rasterLabel(op)))).toList(),
            onChanged: _busy ? null : (op) => setState(() => _rasterOperation = op!),
          ),
          OutlinedButton.icon(onPressed: _busy ? null : _runRaster,
            icon: const Icon(Icons.tune),
            label: Text(t('Applica ritocco offline', 'Apply offline edit', 'Appliquer hors ligne', 'Aplicar sin conexión'))),
          if (_mask != null) _preview(_mask!),
          Text('${t('Intensità modifica', 'Edit strength', 'Intensité', 'Intensidad')}: ${_strength.toStringAsFixed(2)}'),
          Slider(value: _strength, onChanged: _busy ? null : (v) => setState(() => _strength = v)),
        ],
        FilledButton.icon(onPressed: _busy ? null : _run,
          icon: const Icon(Icons.auto_awesome),
          label: Text(_source == null
            ? t('Genera immagine', 'Generate image', 'Générer', 'Generar imagen')
            : t('Modifica immagine', 'Edit image', 'Modifier', 'Modificar imagen'))),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_output != null) ...[
          const SizedBox(height: 16),
          Text(_outputIsRaster ? t('Risultato del ritocco locale', 'Local raster result',
              'Résultat de la retouche locale', 'Resultado de edición local')
            : t('Risultato elaborato da IA', 'AI-processed result',
              'Résultat traité par IA', 'Resultado procesado por IA')),
          _preview(_output!),
          if (_original != null) ExpansionTile(
            title: Text(t('Confronta con la foto originale', 'Compare with original',
                'Comparer à la photo originale', 'Comparar con la foto original')),
            children: [_preview(_original!)],
          ),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: _busy ? null : _save,
              icon: const Icon(Icons.save_alt),
              label: Text(t('Salva', 'Save', 'Enregistrer', 'Guardar'))),
            OutlinedButton(onPressed: _busy ? null : () => setState(() {
              _original ??= _output;
              _source = _output;
              _mask = null;
            }), child: Text(t('Modifica risultato', 'Edit result', 'Modifier le résultat', 'Editar resultado'))),
          ]),
        ],
      ],
    )),
  );
}
