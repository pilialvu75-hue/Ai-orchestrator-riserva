import 'dart:typed_data';

void downloadWorkshopJson(List<int> bytes, String filename) =>
    downloadWorkshopFile(bytes, filename, 'application/json');

void downloadWorkshopFile(List<int> bytes, String filename, String mimeType) {
  throw UnsupportedError('Browser downloads are unavailable.');
}

Future<void> downloadWorkshopImage(Uint8List png, {required bool jpeg}) async {
  throw UnsupportedError('Browser downloads are unavailable.');
}

Future<Uint8List> encodeWorkshopJpeg(Uint8List png) async {
  throw UnsupportedError('Browser JPEG export is unavailable.');
}
