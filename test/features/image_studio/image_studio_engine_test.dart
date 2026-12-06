import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const local = 'http://127.0.0.1:7860';
  // A real 1x1 PNG fixture. Mock transport tests verify protocol only.
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aZ1sAAAAASUVORK5CYII=',
  );

  test('text generation uses SDAPI and returns decoded bytes', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async {
      expect(request.url.path, '/sdapi/v1/txt2img');
      final body = jsonDecode(request.body) as Map;
      expect(body['prompt'], 'A blue ceramic mug');
      expect(body['width'], 512);
      expect(body['save_images'], false);
      expect(body.containsKey('init_images'), false);
      return http.Response(jsonEncode({'images': [base64Encode(png)]}), 200);
    }));
    addTearDown(engine.close);
    expect(await engine.generate(origin: local, local: true,
        prompt: 'A blue ceramic mug'), png);
  });

  test('edit sends source and mask to img2img', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async {
      expect(request.url.path, '/sdapi/v1/img2img');
      final body = jsonDecode(request.body) as Map;
      expect(body['init_images'], [base64Encode(png)]);
      expect(body['mask'], base64Encode(png));
      expect(body['denoising_strength'], 0.3);
      return http.Response(jsonEncode({'images': [base64Encode(png)]}), 200);
    }));
    addTearDown(engine.close);
    expect(await engine.generate(origin: local, local: true,
        prompt: 'Paint the mug green', source: png, mask: png, strength: 0.3), png);
  });

  test('photographic edit retains user request and adds fidelity hints', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async {
      final body = jsonDecode(request.body) as Map;
      expect(body['prompt'], startsWith('Change the mug color'));
      expect(body['prompt'], contains('natural textures'));
      expect(body['prompt'], contains('preserve the unrequested details'));
      expect(body['negative_prompt'], startsWith('blur'));
      expect(body['negative_prompt'], contains('inconsistent shadows'));
      expect(body['denoising_strength'], 0.30);
      return http.Response(jsonEncode({'images': [base64Encode(png)]}), 200);
    }));
    addTearDown(engine.close);
    await engine.generate(origin: local, local: true,
        prompt: 'Change the mug color', negativePrompt: 'blur', source: png,
        photographic: true, strength: ImageStudioPhotoProfile.defaultEditStrength);
  });

  test('photographic creation has no reference preservation hint', () {
    final prompt = ImageStudioPhotoProfile.positive(
        'A landscape', editing: false);
    expect(prompt, startsWith('A landscape'));
    expect(prompt, isNot(contains('reference photograph')));
  });

  test('artistic opt-out sends the exact original prompts', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async {
      final body = jsonDecode(request.body) as Map;
      expect(body['prompt'], 'A cartoon sheep');
      expect(body['negative_prompt'], 'blur');
      return http.Response(jsonEncode({'images': [base64Encode(png)]}), 200);
    }));
    addTearDown(engine.close);
    await engine.generate(origin: local, local: true,
        prompt: 'A cartoon sheep', negativePrompt: 'blur', photographic: false);
  });

  test('local never routes to remote and cloud requires HTTPS', () {
    expect(() => ImageStudioEngine.endpoint('https://example.com',
        local: true, edit: false), throwsFormatException);
    expect(() => ImageStudioEngine.endpoint('http://example.com',
        local: false, edit: false), throwsFormatException);
    expect(() => ImageStudioEngine.endpoint('https://user:pass@example.com',
        local: false, edit: false), throwsFormatException);
    expect(ImageStudioEngine.endpoint('https://example.com',
        local: false, edit: true).path, '/sdapi/v1/img2img');
  });

  test('provider error is surfaced without retry or private response body', () async {
    var count = 0;
    final engine = ImageStudioEngine(client: MockClient((request) async {
      count++;
      return http.Response('private response', 403);
    }));
    addTearDown(engine.close);
    await expectLater(engine.generate(origin: local, local: true,
        prompt: 'A mug'), throwsA(isA<StateError>().having(
          (e) => e.message, 'message', 'Image server HTTP 403')));
    expect(count, 1);
  });

  test('invalid response cannot masquerade as an image', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async =>
        http.Response(jsonEncode({'images': [base64Encode([1, 2, 3])]}), 200)));
    addTearDown(engine.close);
    await expectLater(engine.generate(origin: local, local: true,
        prompt: 'A mug'), throwsFormatException);
    expect(() => ImageStudioEngine.extension(Uint8List(0)), throwsFormatException);
  });

  test('reject mask without a source before calling server', () async {
    final engine = ImageStudioEngine(client: MockClient((request) async {
      fail('Unexpected HTTP request');
    }));
    addTearDown(engine.close);
    await expectLater(engine.generate(origin: local, local: true,
        prompt: 'A mug', mask: png), throwsFormatException);
  });
}
