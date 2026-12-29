import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';

/// The interface language is an explicit STT preference only when the user
/// selected one. Keep the existing Italian STT default for system/empty.
String configuredSttLocale(String selectedLanguage) {
  final selected = selectedLanguage.trim();
  return selected.isEmpty || selected == 'system'
      ? AppConstants.sttDefaultLocaleId : selected;
}

class SttLanguageConfigurationException implements Exception {
  const SttLanguageConfigurationException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Nemotron publishes its real per-locale prompt dictionary in ONNX
/// ModelProto.metadata_props (field 14), and an actual GraphProto input
/// named prompt_index. Seek over tensor/node fields and read only bounded
/// input names/metadata, never materialize model weights here.
/// The pinned Sherpa 1.13.6 runtime reads the 'language' stream option and
/// accepts normalized exact locales or base aliases; unknown values fall
/// back to auto, so do not pass an unverified explicit locale.
class NemotronLanguagePrompts {
  NemotronLanguagePrompts._(this._languageIds, this._autoId);
  final Map<String, int> _languageIds;
  final int _autoId;

  static const int _maxFields = 4096;
  static const int _maxGraphFields = 100000;
  static const int _maxGraphInputEntries = 256;
  static const int _maxGraphInputBytes = 512 * 1024;
  static const int _maxEntryBytes = 64 * 1024;
  static const int _maxMetadataBytes = 256 * 1024;

  static String normalize(String value) {
    var text = value.trim().replaceAll('_', '-').toLowerCase();
    if (text.startsWith('<') && text.endsWith('>')) {
      text = text.substring(1, text.length - 1);
    }
    return text;
  }

  /// Reject missing, malformed or unsupported actual model metadata. The
  /// caller may still use explicit auto; no language is invented.
  static Future<NemotronLanguagePrompts?> inspect(File file) async {
    RandomAccessFile? input;
    try {
      final before = await file.stat();
      if (before.type != FileSystemEntityType.file || before.size <= 0) {
        return null;
      }
      input = await file.open();
      final size = await input.length();
      if (size != before.size) return null;
      final metadata = <String, String>{};
      var metadataBytes = 0;
      var fields = 0;
      var graphSeen = false;
      var hasPromptInput = false;
      while (await input.position() < size) {
        if (++fields > _maxFields) return null;
        final tag = await _fileVarint(input, size);
        final field = tag >> 3;
        final wire = tag & 7;
        if (field <= 0 || field > 0x1fffffff) return null;
        if (wire == 0) {
          await _fileVarint(input, size);
        } else if (wire == 1 || wire == 5) {
          await _skip(input, size, wire == 1 ? 8 : 4);
        } else if (wire == 2) {
          final length = await _fileVarint(input, size);
          final position = await input.position();
          if (length > size - position) return null;
          if (field == 7) {
            if (graphSeen) return null;
            graphSeen = true;
            hasPromptInput = await _graphHasPromptInput(input, position + length);
            continue;
          }
          if (field != 14) {
            await _skip(input, size, length);
            continue;
          }
          if (length > _maxEntryBytes ||
              length > _maxMetadataBytes - metadataBytes) return null;
          metadataBytes += length;
          final entry = await input.read(length);
          if (entry.length != length) return null;
          final pair = _metadataEntry(entry);
          if (metadata.containsKey(pair.$1)) return null;
          metadata[pair.$1] = pair.$2;
        } else {
          return null;
        }
      }
      final after = await file.stat();
      if (after.type != before.type || after.size != before.size ||
          after.modified != before.modified || after.changed != before.changed) {
        return null;
      }
      if (!graphSeen || !hasPromptInput) return null;
      final source = metadata['prompt_dictionary'];
      if (source == null) return null;
      final decoded = jsonDecode(source);
      if (decoded is! Map || decoded.isEmpty || decoded.length > 128) return null;
      final languages = <String, int>{};
      if (decoded.keys.any((key) => key is! String)) return null;
      // The pinned native JSON object iterates lexical key order before
      // adding base-language aliases. Mirror its first-insertion rule.
      final keys = decoded.keys.cast<String>().toList()..sort();
      for (final key in keys) {
        final id = decoded[key];
        if (id is! int || id < 0 || id > 1000000) return null;
        // The published Nemotron 3.5 encoder includes two redundant compact
        // legacy aliases. Never expose them as selectable locales; accept only
        // the exact spellings with matching authoritative canonical entries.
        final legacyCanonical = const {'enGB': 'en-GB', 'esES': 'es-ES'}[key];
        if (legacyCanonical != null) {
          if (decoded[legacyCanonical] != id) return null;
          continue;
        }
        final locale = normalize(key);
        if (!RegExp(r'^(auto|[a-z]{2,3}(-[a-z0-9]{2,8})*)$').hasMatch(locale) ||
            languages.containsKey(locale)) return null;
        languages[locale] = id;
      }
      final autoId = languages['auto'];
      final declaredAuto = metadata['auto_prompt_id'];
      if (autoId == null || languages.length < 2 ||
          (declaredAuto != null && int.tryParse(declaredAuto) != autoId)) {
        return null;
      }
      for (final entry in languages.entries.toList(growable: false)) {
        final separator = entry.key.indexOf('-');
        if (separator > 0) {
          languages.putIfAbsent(entry.key.substring(0, separator), () => entry.value);
        }
      }
      return NemotronLanguagePrompts._(Map.unmodifiable(languages), autoId);
    } on Object {
      return null;
    } finally {
      try { await input?.close(); } on Object { /* best effort */ }
    }
  }

  String resolve(String requested) {
    final locale = normalize(requested);
    final id = _languageIds[locale];
    // An apparent explicit language whose native prompt is auto is not
    // qualified. This also applies to a derived base-language alias.
    if (id != null && (locale == 'auto' || id != _autoId)) return locale;
    throw const SttLanguageConfigurationException(
        'Lingua di riconoscimento non supportata dal modello vocale.');
  }

  /// GraphProto.input = field 11, ValueInfoProto.name = field 1.
  /// A metadata string or a tensor/node named prompt_index is insufficient.
  static Future<bool> _graphHasPromptInput(RandomAccessFile input, int end) async {
    var fields = 0;
    var inputEntries = 0;
    var inputBytes = 0;
    while (await input.position() < end) {
      if (++fields > _maxGraphFields) throw const FormatException('ONNX graph bounds');
      final tag = await _fileVarint(input, end);
      final field = tag >> 3;
      final wire = tag & 7;
      if (field <= 0 || field > 0x1fffffff) throw const FormatException('ONNX graph tag');
      if (wire == 0) {
        await _fileVarint(input, end);
      } else if (wire == 1 || wire == 5) {
        await _skip(input, end, wire == 1 ? 8 : 4);
      } else if (wire == 2) {
        final length = await _fileVarint(input, end);
        final position = await input.position();
        if (length > end - position) throw const FormatException('ONNX graph field');
        if (field != 11) {
          await _skip(input, end, length);
          continue;
        }
        if (++inputEntries > _maxGraphInputEntries ||
            length > _maxEntryBytes ||
            length > _maxGraphInputBytes - inputBytes) {
          throw const FormatException('ONNX graph input bounds');
        }
        inputBytes += length;
        final entry = await input.read(length);
        if (entry.length != length) throw const FormatException('ONNX graph input');
        if (_valueInfoName(entry) == 'prompt_index') {
          // The native recognizer validates remaining graph content. We
          // only prove the precise input name, then seek to top-level metadata.
          await input.setPosition(end);
          return true;
        }
      } else {
        throw const FormatException('ONNX graph wire type');
      }
    }
    return false;
  }

  static String? _valueInfoName(Uint8List bytes) {
    var position = 0;
    int varint() {
      var value = 0;
      for (var shift = 0; shift <= 56; shift += 7) {
        if (position >= bytes.length) throw const FormatException('ONNX value info');
        final byte = bytes[position++];
        value |= (byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) return value;
      }
      throw const FormatException('ONNX value info varint');
    }
    String? name;
    while (position < bytes.length) {
      final tag = varint();
      final field = tag >> 3;
      final wire = tag & 7;
      if (field <= 0 || field > 0x1fffffff || (field == 1 && wire != 2)) {
        throw const FormatException('ONNX value info field');
      }
      if (wire == 0) {
        varint();
      } else if (wire == 1 || wire == 5 || wire == 2) {
        final length = wire == 2 ? varint() : (wire == 1 ? 8 : 4);
        if (length > bytes.length - position) throw const FormatException('ONNX value info bounds');
        if (field == 1) {
          if (wire != 2 || name != null || length > 1024) {
            throw const FormatException('ONNX value info name');
          }
          name = utf8.decode(bytes.sublist(position, position + length));
        }
        position += length;
      } else {
        throw const FormatException('ONNX value info wire type');
      }
    }
    return name;
  }

  static Future<int> _fileVarint(RandomAccessFile input, int size) async {
    var value = 0;
    final available = size - await input.position();
    for (var shift = 0; shift <= 56; shift += 7) {
      if (shift ~/ 7 >= available) throw const FormatException('ONNX varint');
      final byte = await input.readByte();
      if (byte < 0) throw const FormatException('ONNX varint');
      value |= (byte & 0x7f) << shift;
      if ((byte & 0x80) == 0) return value;
    }
    throw const FormatException('ONNX varint bounds');
  }

  static Future<void> _skip(RandomAccessFile input, int size, int count) async {
    final position = await input.position();
    if (count < 0 || count > size - position) {
      throw const FormatException('ONNX field bounds');
    }
    await input.setPosition(position + count);
  }

  static (String, String) _metadataEntry(Uint8List bytes) {
    var position = 0;
    int varint() {
      var value = 0;
      for (var shift = 0; shift <= 56; shift += 7) {
        if (position >= bytes.length) throw const FormatException('ONNX entry');
        final byte = bytes[position++];
        value |= (byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) return value;
      }
      throw const FormatException('ONNX entry varint');
    }
    String? key, value;
    while (position < bytes.length) {
      final tag = varint();
      final length = varint();
      if (length > bytes.length - position) throw const FormatException('ONNX entry bounds');
      final text = utf8.decode(bytes.sublist(position, position + length));
      position += length;
      if (tag == 10 && key == null) {
        key = text;
      } else if (tag == 18 && value == null) {
        value = text;
      } else {
        throw const FormatException('ONNX metadata entry');
      }
    }
    if (key == null || key.isEmpty || value == null) {
      throw const FormatException('ONNX metadata entry missing');
    }
    return (key, value);
  }
}

/// One bounded cache per engine. Android may unload the recognizer before
/// inference and recreate it on the next turn; do not re-scan an unchanged
/// encoder. Canonical path/size/mtime/ctime distinguish ordinary replacement,
/// not an OS descriptor lease or cryptographic model identity.
class NemotronLanguagePromptQualification {
  const NemotronLanguagePromptQualification._(this._path, this._stat, this.prompts);
  final String _path;
  final FileStat _stat;
  final NemotronLanguagePrompts? prompts;

  static bool _same(FileStat a, FileStat b) => a.type == b.type &&
      a.size == b.size && a.modified == b.modified && a.changed == b.changed;

  Future<bool> stillMatches(File file) async {
    try {
      final path = await file.resolveSymbolicLinks();
      if (path != _path) return false;
      final now = await File(path).stat();
      return _same(_stat, now) && path == await file.resolveSymbolicLinks();
    } on Object {
      return false;
    }
  }
}

class NemotronLanguagePromptCache {
  NemotronLanguagePromptQualification? _qualification;
  final Future<NemotronLanguagePrompts?> Function(File) _inspect;

  NemotronLanguagePromptCache({
    Future<NemotronLanguagePrompts?> Function(File)? inspector,
  }) : _inspect = inspector ?? NemotronLanguagePrompts.inspect;

  Future<NemotronLanguagePromptQualification?> qualify(File file) async {
    try {
      final path = await file.resolveSymbolicLinks();
      final resolved = File(path);
      final before = await resolved.stat();
      if (before.type != FileSystemEntityType.file || before.size <= 0) return null;
      final cached = _qualification;
      if (cached != null && cached._path == path &&
          NemotronLanguagePromptQualification._same(cached._stat, before)) {
        return path == await file.resolveSymbolicLinks() ? cached : null;
      }
      final prompts = await _inspect(resolved);
      final after = await resolved.stat();
      if (!NemotronLanguagePromptQualification._same(before, after) ||
          path != await file.resolveSymbolicLinks()) {
        return null;
      }
      return _qualification =
          NemotronLanguagePromptQualification._(path, after, prompts);
    } on Object {
      return null;
    }
  }

  Future<NemotronLanguagePrompts?> read(File file) async =>
      (await qualify(file))?.prompts;
}

/// One stream owner: explicit locale is resolved before creation, applied
/// before microphone capture, and the unowned stream is freed once on
/// setOption failure. The caller owns a returned stream.
({T stream, String requested, String? applied}) prepareSttLanguageStream<T>({
  required String localeId,
  required bool nemotron,
  required NemotronLanguagePrompts? prompts,
  required T Function() create,
  required void Function(T stream, String language) setLanguage,
  required void Function(T stream) free,
}) {
  final requested = NemotronLanguagePrompts.normalize(
      localeId.trim().isEmpty ? AppConstants.sttDefaultLocaleId : localeId);
  // Preserve other models' existing behavior and explicitly requested auto.
  if (!nemotron || requested == 'auto') {
    return (stream: create(), requested: requested, applied: null);
  }
  if (prompts == null) {
    throw const SttLanguageConfigurationException(
        'Lingua non verificabile: ripara il modello vocale Nemotron 3.5.');
  }
  final language = prompts.resolve(requested);
  final stream = create();
  try {
    setLanguage(stream, language);
    return (stream: stream, requested: requested, applied: language);
  } on Object {
    try { free(stream); } on Object { /* never retry an uncertain free */ }
    throw const SttLanguageConfigurationException(
        'Impossibile impostare la lingua del microfono. Ripara il motore vocale.');
  }
}

/// One start operation owns the path up to recorder subscription. Stop
/// invalidates that lease immediately but does not permit a second start
/// until the first startup has finished its async cleanup.
class SttCaptureGate {
  int _epoch = 0;
  int? _startingLease;
  Completer<void>? _startDone;
  Future<void>? _stopping;
  bool get starting => _startingLease != null;
  bool get stopping => _stopping != null;

  Future<int?> beginAfterStop() async {
    final requestedEpoch = _epoch;
    while (_stopping != null) {
      await _stopping!;
      if (requestedEpoch != _epoch) return null;
    }
    if (starting || requestedEpoch != _epoch) return null;
    final lease = ++_epoch;
    _startingLease = lease;
    _startDone = Completer<void>();
    return lease;
  }

  bool isCurrent(int lease) => _epoch == lease;
  void finish(int lease) {
    if (_startingLease == lease) {
      _startingLease = null;
      final done = _startDone;
      _startDone = null;
      done?.complete();
    }
  }

  /// Invalidate current callbacks synchronously; wait for an old startup's
  /// own cleanup, then reserve close through to completion. A new start
  /// cannot enter the recorder while this exact stop still owns it.
  Future<void> stop(Future<void> Function() close) {
    // Every explicit stop invalidates starts already queued behind an old
    // close. Coalesce only the teardown work, never the cancellation epoch.
    _epoch++;
    final pending = _stopping;
    if (pending != null) return pending;
    final startDone = _startDone?.future;
    late Future<void> work;
    work = Future<void>.microtask(() async {
      if (startDone != null) await startDone;
      await close();
    }).whenComplete(() {
      if (identical(_stopping, work)) _stopping = null;
    });
    _stopping = work;
    return work;
  }
}
