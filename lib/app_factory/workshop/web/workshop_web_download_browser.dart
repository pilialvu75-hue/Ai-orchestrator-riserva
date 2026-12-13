// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:convert';
import 'dart:html' as html;
import 'dart:typed_data';

void downloadWorkshopJson(List<int> bytes, String filename) =>
    downloadWorkshopFile(bytes, filename, 'application/json');

void downloadWorkshopFile(List<int> bytes, String filename, String mimeType) {
  final blob = html.Blob([Uint8List.fromList(bytes)], mimeType);
  final url = html.Url.createObjectUrlFromBlob(blob);
  final link = html.AnchorElement(href: url)..download = filename;
  html.document.body!.append(link);
  link.click();
  link.remove();
  Future<void>.delayed(const Duration(seconds: 10), () {
    html.Url.revokeObjectUrl(url);
  });
}

/// Convert only on this device. Both the temporary source and exported file
/// are blob URLs; there is no image upload or extra provider request.
Future<void> downloadWorkshopImage(Uint8List png, {required bool jpeg}) async {
  if (jpeg) {
    final bytes = await encodeWorkshopJpeg(png);
    downloadWorkshopFile(bytes, 'foto-aivexus.jpg', 'image/jpeg');
  } else {
    downloadWorkshopFile(png, 'foto-aivexus.png', 'image/png');
  }
}

Future<Uint8List> encodeWorkshopJpeg(Uint8List png) async {
  final url = html.Url.createObjectUrlFromBlob(html.Blob([png], 'image/png'));
  try {
    final image = html.ImageElement();
    final ready = Future.any<void>([
      image.onLoad.first.then((_) {}),
      image.onError.first
          .then((_) => throw const FormatException('Invalid raster')),
    ]);
    image.src = url;
    await ready.timeout(const Duration(seconds: 10));
    final width = image.naturalWidth;
    final height = image.naturalHeight;
    if (width < 1 || height < 1 || width * height > 16 * 1024 * 1024) {
      throw const FormatException('Raster exceeds JPEG export limits');
    }
    final canvas = html.CanvasElement(width: width, height: height);
    canvas.context2D
      ..fillStyle = '#ffffff'
      ..fillRect(0, 0, width, height)
      ..drawImage(image, 0, 0);
    // Reject a browser encoder fallback to PNG.
    final jpeg = canvas.toDataUrl('image/jpeg', 0.92);
    const prefix = 'data:image/jpeg;base64,';
    if (!jpeg.startsWith(prefix)) {
      throw const FormatException('JPEG export is unavailable');
    }
    return base64Decode(jpeg.substring(prefix.length));
  } finally {
    html.Url.revokeObjectUrl(url);
  }
}
