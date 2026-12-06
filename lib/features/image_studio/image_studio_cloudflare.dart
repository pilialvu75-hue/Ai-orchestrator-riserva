import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:http/http.dart' as http;

/// Cloudflare-hosted FLUX.2 Klein 4B, using the documented multipart API.
/// The caller must obtain consent for the specific request and configure
/// their own Workers AI account. No retry or alternate provider on refusal.
class ImageStudioCloudflare {
  ImageStudioCloudflare({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  static const model = '@cf/black-forest-labs/flux-2-klein-4b';
  static const _timeout = Duration(minutes: 3);
  static const _maxResponse = 32 * 1024 * 1024;

  static Uri endpoint(String accountId) {
    final account = accountId.trim();
    if (!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(account)) {
      throw const FormatException('Invalid Cloudflare account ID');
    }
    return Uri.https('api.cloudflare.com', '/client/v4/accounts/$account/ai/run/$model');
  }

  /// The published input contract limits reference images to below 512x512.
  /// Resize a temporary copy only; the original and its preview stay intact.
  static Future<Uint8List> prepareReference(Uint8List bytes) async {
    ImageStudioEngine.extension(bytes);
    if (bytes.length > ImageStudioEngine.maxImageBytes) {
      throw const FormatException('Reference exceeds memory budget');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w <= 0 || h <= 0 || w * h > 32 * 1024 * 1024) {
        throw const FormatException('Reference dimensions exceed memory budget');
      }
      final largest = w > h ? w : h;
      final scale = largest > 511 ? 511 / largest : 1.0;
      final width = (w * scale).round().clamp(1, 511).toInt();
      final height = (h * scale).round().clamp(1, 511).toInt();
      codec = await descriptor.instantiateCodec(targetWidth: width, targetHeight: height);
      image = (await codec.getNextFrame()).image;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw const FormatException('Reference encoding failed');
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  Future<Uint8List> generate({
    required String accountId, required String token, required String prompt,
    required int width, required int height, Uint8List? source,
  }) async {
    final uri = endpoint(accountId);
    if (token.trim().isEmpty || prompt.trim().isEmpty ||
        width < 256 || height < 256 || width > 1920 || height > 1920 ||
        width % 8 != 0 || height % 8 != 0) {
      throw const FormatException('Invalid Cloudflare image parameters');
    }
    final request = http.MultipartRequest('POST', uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${token.trim()}'
      ..fields['prompt'] = prompt
      ..fields['width'] = '$width'
      ..fields['height'] = '$height';
    if (source != null) {
      request.files.add(http.MultipartFile.fromBytes(
          'input_image_0', await prepareReference(source), filename: 'reference.png'));
    }
    final response = await _client.send(request).timeout(_timeout);
    if (response.statusCode != 200) {
      await response.stream.listen((_) {}).cancel();
      throw StateError('Cloudflare image HTTP ${response.statusCode}');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(_timeout)) {
      if (builder.length + chunk.length > _maxResponse) {
        throw const FormatException('Cloudflare response exceeds memory budget');
      }
      builder.add(chunk);
    }
    final data = jsonDecode(utf8.decode(builder.takeBytes()));
    if (data is! Map || data['success'] == false) {
      throw StateError('Cloudflare image request rejected');
    }
    final result = data['result'];
    final encoded = result is Map ? result['image'] : data['image'];
    if (encoded is! String || encoded.isEmpty) {
      throw const FormatException('Cloudflare returned no image');
    }
    final output = base64Decode(encoded);
    if (output.length > ImageStudioEngine.maxImageBytes) {
      throw const FormatException('Cloudflare image exceeds memory budget');
    }
    ImageStudioEngine.extension(output);
    return output;
  }

  void close() => _client.close();
}
