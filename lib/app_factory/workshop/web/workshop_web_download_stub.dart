void downloadWorkshopJson(List<int> bytes, String filename) =>
    downloadWorkshopFile(bytes, filename, 'application/json');

void downloadWorkshopFile(List<int> bytes, String filename, String mimeType) {
  throw UnsupportedError('Browser downloads are unavailable.');
}
