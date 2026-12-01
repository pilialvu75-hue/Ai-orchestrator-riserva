import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_cloudflare.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_setup.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = '0123456789abcdef0123456789abcdef';
  final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aZ1sAAAAASUVORK5CYII=');

  test('GPU discovery accepts only actual device list entries', () {
    final tab = String.fromCharCode(9);
    final newline = String.fromCharCode(10);
    final devices = ['CPU${tab}Host CPU', 'CUDA0${tab}NVIDIA GeForce RTX 4060',
        'Vulkan0${tab}Integrated graphics'].join(newline);
    expect(ImageStudioSetup.containsBackend(devices, 'cuda'), true);
    expect(ImageStudioSetup.containsBackend(devices, 'vulkan'), true);
    expect(ImageStudioSetup.containsBackend('message: CUDA0 available', 'cuda'), false);
    expect(ImageStudioSetup.containsBackend('CPU${tab}cuda0 in description', 'cuda'), false);
    expect(ImageStudioSetup.containsBackend(devices, 'cpu'), false);
  });

  test('installer only accepts HTTPS official distribution hosts', () {
    for (final url in [
      'https://api.github.com/repos/leejet/stable-diffusion.cpp',
      'https://release-assets.githubusercontent.com/file',
      'https://cas-bridge.xethub.hf.co/file',
      'https://huggingface.co/Comfy-Org/stable-diffusion-1.5',
    ]) {
      expect(ImageStudioSetup.allowedHost(Uri.parse(url)), true, reason: url);
    }
    for (final url in [
      'http://github.com/file',
      'https://github.com.attacker.test/file',
      'https://user@github.com/file',
      'https://example.com/file',
    ]) {
      expect(ImageStudioSetup.allowedHost(Uri.parse(url)), false, reason: url);
    }
  });

  test('installer rejects traversal, aliases and Windows device paths', () {
    expect(ImageStudioSetup.safeArchivePath('bin/sd-cli.exe'), true);
    for (final path in [
      '../outside.exe', 'bin/../outside.exe', '/root.exe',
      'C:/root.exe', r'..\root.exe', 'bin//sd-cli.exe',
      'bin/CON.txt', 'bin/file.exe:stream', 'bin/file.exe ',
    ]) {
      expect(ImageStudioSetup.safeArchivePath(path), false, reason: path);
    }
  });

  test('extracts valid runtime layout without executing the binary', () async {
    final temp = await Directory.systemTemp.createTemp('image-setup-test-');
    addTearDown(() => temp.delete(recursive: true));
    final zip = File(p.join(temp.path, 'runtime.zip'));
    final archive = Archive()
      ..addFile(ArchiveFile('bin/sd-cli.exe', 3, [1, 2, 3]))
      ..addFile(ArchiveFile('bin/runtime.dll', 2, [4, 5]));
    await zip.writeAsBytes(ZipEncoder().encode(archive)!);
    final dest = Directory(p.join(temp.path, 'runtime'))..createSync();
    expect(ImageStudioSetup.extractRuntime(zip.path, dest.path), 'bin/sd-cli.exe');
    expect(File(p.join(dest.path, 'bin', 'sd-cli.exe')).readAsBytesSync(), [1, 2, 3]);
    expect(File(p.join(dest.path, 'bin', 'runtime.dll')).existsSync(), true);
  });

  test('unsafe zip entry aborts before extraction', () async {
    final temp = await Directory.systemTemp.createTemp('image-unsafe-test-');
    addTearDown(() => temp.delete(recursive: true));
    final zip = File(p.join(temp.path, 'bad.zip'));
    final archive = Archive()
      ..addFile(ArchiveFile('bin/sd-cli.exe', 1, [1]))
      ..addFile(ArchiveFile('../escape.txt', 1, [2]));
    await zip.writeAsBytes(ZipEncoder().encode(archive)!);
    final dest = Directory(p.join(temp.path, 'runtime'))..createSync();
    expect(() => ImageStudioSetup.extractRuntime(zip.path, dest.path), throwsFormatException);
    expect(dest.listSync(), isEmpty);
    expect(File(p.join(temp.path, 'escape.txt')).existsSync(), false);
  });

  test('Cloudflare uses the fixed endpoint and multipart payload', () async {
    final engine = ImageStudioCloudflare(client: MockClient((request) async {
      expect(request.url.host, 'api.cloudflare.com');
      expect(request.url.path, contains('/accounts/$account/ai/run/'));
      expect(request.headers['authorization'], 'Bearer fixture-token');
      expect(request.headers['content-type'], startsWith('multipart/form-data;'));
      expect(request.body, contains('A wooden toy train'));
      expect(request.body, contains('name="width"'));
      return http.Response(jsonEncode({
        'success': true, 'result': {'image': base64Encode(png)},
      }), 200);
    }));
    addTearDown(engine.close);
    expect(await engine.generate(accountId: account, token: 'fixture-token',
        prompt: 'A wooden toy train', width: 512, height: 512), png);
  });

  test('cloud refusal stops after one request', () async {
    var count = 0;
    final engine = ImageStudioCloudflare(client: MockClient((request) async {
      count++;
      return http.Response('denied', 403);
    }));
    addTearDown(engine.close);
    await expectLater(engine.generate(accountId: account, token: 'fixture-token',
      prompt: 'A wooden toy train', width: 512, height: 512), throwsStateError);
    expect(count, 1);
  });

  test('invalid cloud account cannot change destination', () {
    expect(() => ImageStudioCloudflare.endpoint('../test'), throwsFormatException);
    expect(() => ImageStudioCloudflare.endpoint('https://example.com'), throwsFormatException);
    expect(ImageStudioCloudflare.endpoint(account).scheme, 'https');
  });

  test('cloud response must contain real raster data', () async {
    final engine = ImageStudioCloudflare(client: MockClient((request) async =>
        http.Response(jsonEncode({
          'success': true, 'result': {'image': base64Encode(Uint8List(3))},
        }), 200)));
    addTearDown(engine.close);
    await expectLater(engine.generate(accountId: account, token: 'fixture-token',
      prompt: 'A wooden toy train', width: 512, height: 512), throwsFormatException);
  });
}
