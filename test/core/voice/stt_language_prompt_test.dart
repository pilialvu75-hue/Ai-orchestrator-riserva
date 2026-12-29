import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/core/voice/stt_language_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> varint(int value) {
  final bytes = <int>[];
  while (value >= 128) {
    bytes.add((value & 127) | 128);
    value >>= 7;
  }
  bytes.add(value);
  return bytes;
}

List<int> field(int number, List<int> bytes) =>
    [...varint((number << 3) | 2), ...varint(bytes.length), ...bytes];

List<int> metadata(String key, String value) =>
    field(14, [...field(1, utf8.encode(key)), ...field(2, utf8.encode(value))]);

Future<File> fixture(Directory dir, {String? dictionary, bool duplicate = false,
    bool hasPromptInput = true, String inputName = 'prompt_index',
    String autoId = '101', List<List<int>> priorInputs = const []}) async {
  final file = File('${dir.path}/encoder.onnx');
  final output = await file.open(mode: FileMode.write);
  try {
    // Sparse graph fixture: parser must seek over the graph field,
    // not materialize the weights in memory. Keep even Windows CI disk small.
    const nodeBytes = 8 * 1024 * 1024;
    final nodeHeader = [0x0a, ...varint(nodeBytes)]; // GraphProto.node
    final name = field(1, utf8.encode(inputName)); // ValueInfoProto.name
    // An output named prompt_index must NOT qualify a missing graph input.
    final input = field(hasPromptInput ? 11 : 12, name);
    final graphBytes = nodeHeader.length + nodeBytes + input.length +
        priorInputs.fold<int>(0, (total, bytes) => total + bytes.length);
    await output.writeFrom([0x3a, ...varint(graphBytes)]);
    await output.writeFrom(nodeHeader);
    await output.setPosition(await output.position() + nodeBytes);
    for (final prior in priorInputs) {
      await output.writeFrom(prior);
    }
    await output.writeFrom(input);
    await output.writeFrom(metadata('model_author', 'NeMo'));
    if (dictionary != null) {
      await output.writeFrom(metadata('prompt_dictionary', dictionary));
      if (duplicate) await output.writeFrom(metadata('prompt_dictionary', dictionary));
    }
    await output.writeFrom(metadata('auto_prompt_id', autoId));
  } finally {
    await output.close();
  }
  return file;
}

void main() {
  late Directory directory;
  const dictionary = '{"auto":101,"it-IT":1,"fr-FR":2,"fr-CA":3,'
      '"en-US":4,"en-GB":5,"de-DE":6,"es-ES":7}';
  setUp(() async { directory = await Directory.systemTemp.createTemp('stt-prompt-'); });
  tearDown(() async { await directory.delete(recursive: true); });

  test('actual ONNX metadata qualifies exact locales and base aliases', () async {
    final file = await fixture(directory, dictionary: dictionary);
    final prompts = await NemotronLanguagePrompts.inspect(file);
    expect(prompts, isNotNull);
    final qualified = prompts!;
    expect(qualified.resolve('it_IT'), 'it-it');
    expect(qualified.resolve('it-IT'), 'it-it');
    expect(qualified.resolve('it'), 'it');
    expect(qualified.resolve('fr-FR'), 'fr-fr');
    expect(qualified.resolve('fr-CA'), 'fr-ca');
    expect(qualified.resolve('EN_GB'), 'en-gb');
    expect(qualified.resolve('de'), 'de');
    expect(qualified.resolve('es'), 'es');
    expect(() => qualified.resolve('xx'), throwsA(isA<SttLanguageConfigurationException>()));
    expect(() => qualified.resolve('it-CH'), throwsA(isA<SttLanguageConfigurationException>()));
  });

  test('published Nemotron 3.5 dictionary qualifies Italian and French streams', () async {
    // Metadata from the publisher's 657601403-byte June 11 INT8 encoder.
    // The full ONNX fixture is sparse; no model download is needed in tests.
    const published =
        '{"af-ZA":54,"am-ET":49,"ar":7,"ar-AR":7,"auto":101,"ay-BO":81,'
        '"az-AZ":66,"bg":30,"bg-BG":30,"bn-IN":36,"cs":22,"cs-CZ":22,'
        '"da":25,"da-DK":25,"de":9,"de-DE":9,"el":21,"el-GR":21,'
        '"en":0,"en-GB":1,"en-US":0,"enGB":1,"es":3,"es-ES":2,'
        '"es-US":3,"esES":2,"et":60,"et-EE":60,"fa-IR":38,"fi":26,'
        '"fi-FI":26,"fr":8,"fr-CA":100,"fr-FR":8,"gn-PY":82,"gu-IN":42,'
        '"ha-NG":50,"haw-US":97,"he-IL":64,"hi":6,"hi-HI":6,"hi-IN":6,'
        '"hr":29,"hr-HR":29,"hu":23,"hu-HU":23,"hy-AM":68,"id-ID":34,'
        '"ig-NG":53,"it":15,"it-IT":15,"ja-JA":10,"ja-JP":10,"ka-GE":67,'
        '"km-KH":47,"kn-IN":43,"ko":14,"ko-KO":14,"ko-KR":14,"ku-TR":65,'
        '"ky-KG":71,"ln-CD":58,"lt":31,"lt-LT":31,"lv":61,"lv-LV":61,'
        '"mi-NZ":96,"ml-IN":44,"mr-IN":41,"ms-MY":35,"mt-MT":102,"nah-MX":83,'
        '"nb":103,"nb-NO":103,"ne-NP":46,"nl":16,"nl-NL":16,"nn":104,'
        '"nn-NO":104,"no":27,"no-NO":27,"ny-MW":57,"or-KE":59,"pl":17,'
        '"pl-PL":17,"pt":13,"pt-BR":12,"pt-PT":13,"qu-PE":80,"ro":20,'
        '"ro-RO":20,"ru":11,"ru-RU":11,"rw-RW":55,"si-LK":45,"sk":28,'
        '"sk-SK":28,"sl":62,"sl-SI":62,"sm-WS":98,"so-SO":56,"sv":24,'
        '"sv-SE":24,"sw-KE":48,"ta-IN":39,"te-IN":40,"tg-TJ":70,"th-TH":32,'
        '"to-TO":99,"tr":18,"tr-TR":18,"uk":19,"uk-UA":19,"ur-PK":37,'
        '"uz-UZ":69,"vi-VN":33,"yo-NG":52,"zh-CN":4,"zh-TW":5,"zh-ZH":4,'
        '"zu-ZA":51}';
    final file = await fixture(directory, dictionary: published);
    final prompts = await NemotronLanguagePrompts.inspect(file);
    expect(prompts, isNotNull);
    final calls = <String>[];
    for (final locale in ['it_IT', 'it', 'fr_FR', 'fr', 'fr_CA']) {
      final result = prepareSttLanguageStream(
        localeId: locale, nemotron: true, prompts: prompts,
        create: () => 42,
        setLanguage: (_, language) => calls.add(language),
        free: (_) => fail('unexpected stream free'),
      );
      expect(result.stream, 42);
    }
    expect(calls, ['it-it', 'it', 'fr-fr', 'fr', 'fr-ca']);
    final qualified = prompts!;
    expect(qualified.resolve('en-GB'), 'en-gb');
    expect(qualified.resolve('es-ES'), 'es-es');
    expect(() => qualified.resolve('enGB'), throwsA(isA<SttLanguageConfigurationException>()));
    expect(() => qualified.resolve('esES'), throwsA(isA<SttLanguageConfigurationException>()));
  });

  test('compact legacy aliases require exact matching canonical metadata', () async {
    for (final raw in [
      '{"auto":101,"it-IT":15,"enGB":1}',
      '{"auto":101,"en-GB":1,"enGB":0}',
      '{"auto":101,"es-ES":2,"esES":3}',
      '{"auto":101,"it-IT":15,"itIT":15}',
      '{"auto":101,"en-GB":1,"engb":1}',
    ]) {
      final file = await fixture(directory, dictionary: raw);
      expect(await NemotronLanguagePrompts.inspect(file), isNull);
    }
  });

  test('one bounded cache reuses unchanged encoder and invalidates replacement', () async {
    final file = await fixture(directory, dictionary: dictionary);
    var inspections = 0;
    final cache = NemotronLanguagePromptCache(inspector: (file) async {
      inspections++;
      return NemotronLanguagePrompts.inspect(file);
    });
    final identity = (await cache.qualify(file))!;
    expect(identity.prompts, isNotNull);
    expect(await identity.stillMatches(file), isTrue);
    expect(await cache.read(file), isNotNull);
    expect(inspections, 1);
    await file.setLastModified(DateTime.now().subtract(const Duration(days: 1)));
    expect(await identity.stillMatches(file), isFalse);
    expect(await cache.read(file), isNotNull);
    expect(inspections, 2);
    await fixture(directory, dictionary: '{"auto":101,"en-US":1}');
    final replacement = await cache.read(file);
    expect(replacement, isNotNull);
    expect(inspections, 3);
    expect(() => replacement!.resolve('it-IT'), throwsA(isA<SttLanguageConfigurationException>()));
  });

  test('missing, duplicate, malformed and unsupported metadata fail closed', () async {
    for (final raw in [null, '{}', '{"auto":101,"it-IT":"1"}',
      '{"auto":101,"it-IT":1,"it_it":2}', '{broken']) {
      final file = await fixture(directory, dictionary: raw);
      expect(await NemotronLanguagePrompts.inspect(file), isNull);
    }
    final duplicate = await fixture(directory, dictionary: dictionary, duplicate: true);
    expect(await NemotronLanguagePrompts.inspect(duplicate), isNull);
    await duplicate.writeAsBytes([0x72, 0x7f, 0x0a]);
    expect(await NemotronLanguagePrompts.inspect(duplicate), isNull);
  });

  test('metadata alone or output/tensor name cannot prove actual graph input', () async {
    final missing = await fixture(directory, dictionary: dictionary, hasPromptInput: false);
    expect(await NemotronLanguagePrompts.inspect(missing), isNull);
    final wrong = await fixture(directory, dictionary: dictionary, inputName: 'audio_signal');
    expect(await NemotronLanguagePrompts.inspect(wrong), isNull);
    await wrong.writeAsBytes(metadata('prompt_dictionary', dictionary));
    expect(await NemotronLanguagePrompts.inspect(wrong), isNull);
    final mismatch = await fixture(directory, dictionary: dictionary, autoId: '99');
    expect(await NemotronLanguagePrompts.inspect(mismatch), isNull);
  });

  test('graph input scans cap cumulative entries and bytes before prompt_index', () async {
    final tooMany = await fixture(directory, dictionary: dictionary,
        priorInputs: List<List<int>>.generate(257,
            (index) => field(11, field(1, utf8.encode('audio_$index')))));
    expect(await NemotronLanguagePrompts.inspect(tooMany), isNull);
    final tooLarge = await fixture(directory, dictionary: dictionary,
        priorInputs: List<List<int>>.generate(9,
            (index) => field(11, [
              ...field(1, utf8.encode('audio_$index')),
              ...field(2, List<int>.filled(60 * 1024, 0)),
            ])));
    expect(await NemotronLanguagePrompts.inspect(tooLarge), isNull);
  });

  test('explicit locale or derived alias sharing the auto prompt ID is refused', () async {
    final file = await fixture(directory,
        dictionary: '{"auto":101,"it-IT":101,"fr-CA":101,"fr-FR":2}');
    final prompts = (await NemotronLanguagePrompts.inspect(file))!;
    for (final locale in ['it', 'it-IT', 'fr', 'fr-CA']) {
      expect(() => prompts.resolve(locale), throwsA(isA<SttLanguageConfigurationException>()));
    }
    expect(prompts.resolve('fr-FR'), 'fr-fr');
  });

  test('configure one unowned stream before any caller PCM', () async {
    final file = await fixture(directory, dictionary: dictionary);
    final prompts = await NemotronLanguagePrompts.inspect(file);
    final calls = <String>[];
    final result = prepareSttLanguageStream(
      localeId: 'it_IT', nemotron: true, prompts: prompts,
      create: () { calls.add('create'); return 42; },
      setLanguage: (stream, language) { calls.add('set:$stream:$language'); },
      free: (stream) { calls.add('free:$stream'); },
    );
    expect(result.stream, 42);
    expect(result.applied, 'it-it');
    expect(calls, ['create', 'set:42:it-it']);
    calls.add('caller_pcm');
    expect(calls.last, 'caller_pcm');
  });

  test('explicit locale fails before create if metadata missing or unsupported', () async {
    final file = await fixture(directory, dictionary: dictionary);
    final prompts = await NemotronLanguagePrompts.inspect(file);
    for (final choice in [(null, 'it_IT'), (prompts, 'xx')]) {
      var creates = 0, sets = 0, frees = 0;
      expect(() => prepareSttLanguageStream(
        localeId: choice.$2, nemotron: true, prompts: choice.$1,
        create: () { creates++; return 42; },
        setLanguage: (_, __) { sets++; },
        free: (_) { frees++; },
      ), throwsA(isA<SttLanguageConfigurationException>()));
      expect([creates, sets, frees], [0, 0, 0]);
    }
  });

  test('native language option failure frees exact stream once, never auto-retries', () async {
    final file = await fixture(directory, dictionary: dictionary);
    final prompts = await NemotronLanguagePrompts.inspect(file);
    final calls = <String>[];
    expect(() => prepareSttLanguageStream(
      localeId: 'fr_FR', nemotron: true, prompts: prompts,
      create: () { calls.add('create'); return 42; },
      setLanguage: (stream, language) {
        calls.add('set:$stream:$language');
        throw StateError('native option unavailable');
      },
      free: (stream) { calls.add('free:$stream'); },
    ), throwsA(isA<SttLanguageConfigurationException>()));
    expect(calls, ['create', 'set:42:fr-fr', 'free:42']);
  });

  test('explicit auto and other models retain prior unconditioned stream', () {
    for (final choice in [('auto', true), ('fr-FR', false)]) {
      var creates = 0, sets = 0, frees = 0;
      final result = prepareSttLanguageStream(
        localeId: choice.$1, nemotron: choice.$2, prompts: null,
        create: () { creates++; return 42; },
        setLanguage: (_, __) { sets++; },
        free: (_) { frees++; },
      );
      expect(result.applied, isNull);
      expect([creates, sets, frees], [1, 0, 0]);
    }
    expect(configuredSttLocale('system'), 'it_IT');
    expect(configuredSttLocale(''), 'it_IT');
    expect(configuredSttLocale('fr'), 'fr');
    expect(configuredSttLocale('en'), 'en');
  });

  test('Stop waits for stale startup and delayed exact close before restart', () async {
    final gate = SttCaptureGate();
    final first = (await gate.beginAfterStop())!;
    expect(gate.starting, isTrue);
    expect(await gate.beginAfterStop(), isNull);
    final closeStarted = Completer<void>();
    final allowClose = Completer<void>();
    var closes = 0;
    final stop = gate.stop(() async {
      closes++;
      closeStarted.complete();
      await allowClose.future;
    });
    final duplicate = gate.stop(() async { fail('duplicate close'); });
    expect(identical(stop, duplicate), isTrue);
    expect(gate.isCurrent(first), isFalse);
    int? second;
    final next = gate.beginAfterStop().then((lease) => second = lease);
    await Future<void>.delayed(Duration.zero);
    expect(closeStarted.isCompleted, isFalse);
    expect(second, isNull);
    gate.finish(first);
    await closeStarted.future;
    expect(gate.stopping, isTrue);
    expect(second, isNull);
    allowClose.complete();
    await stop;
    await next;
    expect(closes, 1);
    expect(second, isNotNull);
    expect(gate.isCurrent(second!), isTrue);
    gate.finish(first);
    expect(gate.starting, isTrue);
    gate.finish(second!);
    expect(gate.starting, isFalse);
  });

  test('second Stop cancels a start queued behind the first Stop without double close', () async {
    final gate = SttCaptureGate();
    final initial = (await gate.beginAfterStop())!;
    gate.finish(initial);
    final closeEntered = Completer<void>();
    final allowClose = Completer<void>();
    var closes = 0;
    final stopA = gate.stop(() async {
      closes++;
      closeEntered.complete();
      await allowClose.future;
    });
    await closeEntered.future;
    final waitingStart = gate.beginAfterStop();
    await Future<void>.delayed(Duration.zero);
    final stopB = gate.stop(() async { fail('duplicate close must coalesce'); });
    expect(identical(stopA, stopB), isTrue);
    allowClose.complete();
    await stopA;
    expect(await waitingStart, isNull);
    expect(closes, 1);
    expect(gate.starting, isFalse);
    final fresh = (await gate.beginAfterStop())!;
    expect(gate.isCurrent(fresh), isTrue);
    gate.finish(fresh);
  });

  test('old Stop owns delayed teardown even when previous start already finished', () async {
    final gate = SttCaptureGate();
    final first = (await gate.beginAfterStop())!;
    gate.finish(first);
    final closeEntered = Completer<void>();
    final allowClose = Completer<void>();
    final stop = gate.stop(() async {
      closeEntered.complete();
      await allowClose.future;
    });
    await closeEntered.future;
    int? next;
    final restart = gate.beginAfterStop().then((lease) => next = lease);
    await Future<void>.delayed(Duration.zero);
    expect(next, isNull);
    allowClose.complete();
    await stop;
    await restart;
    expect(next, isNotNull);
    expect(gate.isCurrent(first), isFalse);
    expect(gate.isCurrent(next!), isTrue);
    gate.finish(next!);
  });
}
