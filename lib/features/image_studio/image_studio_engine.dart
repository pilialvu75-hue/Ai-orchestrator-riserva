import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Optional photographic quality profile. It does not replace the user's
/// description, remove provenance, or promise that a result is authentic.
class ImageStudioPhotoProfile {
  static const defaultEditStrength = 0.30;
  static const _quality =
      'photographic rendering, natural textures, coherent lighting, '
      'realistic shadows and perspective, accurate anatomy';
  static const _preserve =
      'preserve the unrequested details of the reference photograph';
  static const _avoid =
      'cartoon, illustration, waxy skin, malformed anatomy, '
      'inconsistent shadows, distorted perspective, excessive smoothing';

  static String positive(String prompt, {required bool editing}) =>
      [prompt, _quality, if (editing) _preserve].join(', ');

  static String negative(String prompt) =>
      [if (prompt.trim().isNotEmpty) prompt, _avoid].join(', ');
}

/// Stateless adapter for the documented Stable Diffusion WebUI API.
/// Also compatible with recent stable-diffusion.cpp sd-server versions.
class ImageStudioEngine {
  ImageStudioEngine({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  static bool _running = false;
  static const maxImageBytes = 20 * 1024 * 1024;
  static const _maxResponseBytes = 32 * 1024 * 1024;
  static const _timeout = Duration(minutes: 5);

  static Uri endpoint(String origin, {required bool local, required bool edit}) {
    final uri = Uri.tryParse(origin.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('Invalid server origin');
    }
    final loopback = const ['localhost', '127.0.0.1', '::1'].contains(uri.host);
    if (local ? !loopback || !['http', 'https'].contains(uri.scheme)
        : uri.scheme != 'https') {
      throw const FormatException('LOCAL requires loopback; CLOUD requires HTTPS');
    }
    return uri.replace(path: '/sdapi/v1/${edit ? 'img2img' : 'txt2img'}');
  }

  /// Detect the actual output format instead of labeling JPEG as PNG.
  static String extension(Uint8List bytes) {
    if (bytes.length >= 8 &&
        const [137, 80, 78, 71, 13, 10, 26, 10]
            .asMap().entries.every((e) => bytes[e.key] == e.value)) {
      return 'png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 255 && bytes[1] == 216 && bytes[2] == 255) {
      return 'jpg';
    }
    if (bytes.length >= 12 &&
        String.fromCharCodes(bytes.take(4)) == 'RIFF' &&
        String.fromCharCodes(bytes.skip(8).take(4)) == 'WEBP') {
      return 'webp';
    }
    throw const FormatException('Unsupported image format');
  }

  Future<Uint8List> generate({
    required String origin,
    required bool local,
    required String prompt,
    String negativePrompt = '',
    bool photographic = false,
    Uint8List? source,
    Uint8List? mask,
    int width = 512,
    int height = 512,
    int steps = 20,
    double strength = 0.55,
    int seed = -1,
    String username = '',
    String password = '',
    String apiToken = '',
  }) async {
    if (prompt.trim().isEmpty ||
        width < 64 || height < 64 ||
        width > 2048 || height > 2048 ||
        width % 8 != 0 || height % 8 != 0 ||
        steps < 1 || steps > 100 ||
        !strength.isFinite || strength < 0 || strength > 1 ||
        (mask != null && source == null)) {
      throw const FormatException('Invalid generation parameters');
    }
    for (final image in [source, mask]) {
      if (image == null) continue;
      if (image.length > maxImageBytes) {
        throw const FormatException('Image exceeds memory budget');
      }
      extension(image);
    }
    final uri = endpoint(origin, local: local, edit: source != null);
    if (_running) throw StateError('Another image job is running');
    _running = true;
    try {
      final request = http.Request('POST', uri)
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'prompt': photographic
              ? ImageStudioPhotoProfile.positive(prompt, editing: source != null)
              : prompt,
          'negative_prompt': photographic
              ? ImageStudioPhotoProfile.negative(negativePrompt)
              : negativePrompt,
          'width': width,
          'height': height,
          'steps': steps,
          'seed': seed,
          'batch_size': 1,
          'n_iter': 1,
          'save_images': false,
          if (source != null) ...{
            'init_images': [base64Encode(source)],
            'denoising_strength': strength,
            if (mask != null) 'mask': base64Encode(mask),
          },
        });
      if (apiToken.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $apiToken';
      } else if (username.isNotEmpty || password.isNotEmpty) {
        request.headers['Authorization'] =
            'Basic ${base64Encode(utf8.encode('$username:$password'))}';
      }
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode != 200) {
        // Never log provider payloads (they may echo private prompts/images).
        await response.stream.listen((_) {}).cancel();
        throw StateError('Image server HTTP ${response.statusCode}');
      }
      final result = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(_timeout)) {
        if (result.length + chunk.length > _maxResponseBytes) {
          throw const FormatException('Image response exceeds memory budget');
        }
        result.add(chunk);
      }
      final decoded = jsonDecode(utf8.decode(result.takeBytes()));
      if (decoded is! Map || decoded['images'] is! List) {
        throw const FormatException('No image returned by server');
      }
      final images = decoded['images'] as List;
      if (images.isEmpty || images.first is! String) {
        throw const FormatException('No image returned by server');
      }
      final encoded = images.first as String;
      final data = base64Decode(encoded.startsWith('data:image/')
          ? encoded.substring(encoded.indexOf(',') + 1)
          : encoded);
      if (data.length > maxImageBytes) {
        throw const FormatException('Image exceeds memory budget');
      }
      extension(data);
      return data;
    } finally {
      _running = false;
    }
  }

  void close() => _client.close();
}
