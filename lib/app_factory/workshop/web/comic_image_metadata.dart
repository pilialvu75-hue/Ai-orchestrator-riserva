import 'dart:typed_data';

/// Read only bounded container metadata, before handing bytes to an image codec.
/// This does not certify compressed pixels; the actual one-frame decode still
/// validates them. All three formats accepted by Image Studio are supported.
(int, int) comicIntrinsicSize(Uint8List bytes, {int maxEncodedBytes = 3000000}) {
  // The comic response is capped at 4,000,000 base64 characters.
  if (maxEncodedBytes < 12 || bytes.length > maxEncodedBytes || bytes.length < 12) _invalid();
  final data = ByteData.sublistView(bytes);
  if (_matches(bytes, 0, const [137, 80, 78, 71, 13, 10, 26, 10])) {
    return _pngSize(bytes, data);
  }
  if (_matches(bytes, 0, const [255, 216])) {
    return _jpegSize(bytes, data);
  }
  if (_matches(bytes, 0, const [82, 73, 70, 70]) &&
      _matches(bytes, 8, const [87, 69, 66, 80])) {
    return _webpSize(bytes, data);
  }
  _invalid();
}

Never _invalid() => throw const FormatException('Invalid comic image metadata');

bool _matches(Uint8List bytes, int offset, List<int> signature) =>
    offset >= 0 && offset + signature.length <= bytes.length &&
    signature.asMap().entries.every((e) => bytes[offset + e.key] == e.value);

String _fourcc(Uint8List bytes, int offset) =>
    String.fromCharCodes(bytes, offset, offset + 4);

(int, int) _pngSize(Uint8List bytes, ByteData data) {
  if (bytes.length < 45 || data.getUint32(8) != 13 ||
      _fourcc(bytes, 12) != 'IHDR') _invalid();
  final width = data.getUint32(16), height = data.getUint32(20);
  final depth = bytes[24], colorType = bytes[25];
  final validDepth = switch (colorType) {
    0 => const [1, 2, 4, 8, 16].contains(depth),
    2 || 4 || 6 => depth == 8 || depth == 16,
    3 => const [1, 2, 4, 8].contains(depth),
    _ => false,
  };
  if (width == 0 || height == 0 || !validDepth ||
      bytes[26] != 0 || bytes[27] != 0 || bytes[28] > 1 ||
      !_pngCrcMatches(bytes, data, 12, 29)) _invalid();
  var offset = 33; // First complete IHDR chunk, including its CRC.
  var hasData = false;
  while (offset + 12 <= bytes.length) {
    final length = data.getUint32(offset);
    if (length > bytes.length - offset - 12) _invalid();
    final type = _fourcc(bytes, offset + 4);
    final end = offset + 12 + length;
    if (!_pngCrcMatches(bytes, data, offset + 4, end - 4)) _invalid();
    if (type == 'IHDR' || type == 'acTL' ||
        type == 'fcTL' || type == 'fdAT') _invalid();
    if (type == 'IDAT' && length > 0) hasData = true;
    if (type == 'IEND') {
      if (length != 0 || !hasData || end != bytes.length) _invalid();
      return (width, height);
    }
    offset = end;
  }
  _invalid();
}

final _crcTable = List<int>.generate(256, (index) {
  var crc = index;
  for (var bit = 0; bit < 8; bit++) {
    crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
  }
  return crc;
}, growable: false);

bool _pngCrcMatches(Uint8List bytes, ByteData data, int start, int end) {
  var crc = 0xffffffff;
  for (var i = start; i < end; i++) {
    crc = _crcTable[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return ((crc ^ 0xffffffff) >>> 0) == data.getUint32(end);
}

const _jpegSof = {
  0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7,
  0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf,
};

(int, int) _jpegSize(Uint8List bytes, ByteData data) {
  var offset = 2;
  int? width, height;
  var sawScan = false;
  while (offset < bytes.length) {
    if (bytes[offset++] != 0xff) _invalid();
    while (offset < bytes.length && bytes[offset] == 0xff) {
      offset++;
    }
    if (offset >= bytes.length) _invalid();
    final marker = bytes[offset++];
    if (marker == 0xd9) {
      if (!sawScan || width == null || height == null) _invalid();
      // EOI terminates the first codestream; disallow additional payload so
      // e.g. a concatenated image can't be mistaken for a single panel.
      if (offset != bytes.length) _invalid();
      return (width, height);
    }
    if (marker == 0 || marker == 0xd8 ||
        (marker >= 0xd0 && marker <= 0xd7)) _invalid();
    if (marker == 1) continue; // TEM is a standalone marker.
    if (offset + 2 > bytes.length) _invalid();
    final length = data.getUint16(offset);
    if (length < 2 || length > bytes.length - offset) _invalid();
    final end = offset + length;
    if (_jpegSof.contains(marker)) {
      if (length < 8 || width != null) _invalid();
      height = data.getUint16(offset + 3);
      width = data.getUint16(offset + 5);
      final components = bytes[offset + 7];
      if (width == 0 || height == 0 || components == 0 ||
          length != 8 + 3 * components) _invalid();
    }
    if (marker == 0xda) {
      if (width == null || length < 6) _invalid();
      final components = bytes[offset + 2];
      if (components == 0 || length != 6 + 2 * components) _invalid();
      sawScan = true;
      // Entropy data may contain escaped FF bytes and restart markers;
      // progressive JPEGs can contain multiple separate scans.
      offset = end;
      var nextMarker = false;
      while (offset < bytes.length) {
        if (bytes[offset++] != 0xff) continue;
        final prefix = offset - 1;
        while (offset < bytes.length && bytes[offset] == 0xff) {
          offset++;
        }
        if (offset >= bytes.length) _invalid();
        final next = bytes[offset];
        if (next == 0 || (next >= 0xd0 && next <= 0xd7)) {
          offset++;
          continue;
        }
        offset = prefix;
        nextMarker = true;
        break;
      }
      if (!nextMarker) _invalid();
    } else {
      offset = end;
    }
  }
  _invalid();
}

int _le24(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16);

(int, int) _webpSize(Uint8List bytes, ByteData data) {
  if (data.getUint32(4, Endian.little) + 8 != bytes.length) _invalid();
  var offset = 12;
  (int, int)? canvas, image;
  while (offset + 8 <= bytes.length) {
    final type = _fourcc(bytes, offset);
    final length = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    final padded = length + (length & 1);
    if (padded > bytes.length - start) _invalid();
    if (type == 'ANIM' || type == 'ANMF') _invalid();
    if (type == 'VP8X') {
      if (length != 10 || canvas != null || offset != 12 ||
          (bytes[start] & 0xc3) != 0 ||
          bytes[start + 1] != 0 || bytes[start + 2] != 0 ||
          bytes[start + 3] != 0) _invalid(); // Includes animation bit 0x02.
      canvas = (_le24(bytes, start + 4) + 1, _le24(bytes, start + 7) + 1);
    } else if (type == 'VP8 ') {
      if (image != null || length < 10 || (bytes[start] & 1) != 0 ||
          !_matches(bytes, start + 3, const [0x9d, 0x01, 0x2a])) _invalid();
      image = (data.getUint16(start + 6, Endian.little) & 0x3fff,
          data.getUint16(start + 8, Endian.little) & 0x3fff);
    } else if (type == 'VP8L') {
      if (image != null || length < 5 || bytes[start] != 0x2f) _invalid();
      final bits = data.getUint32(start + 1, Endian.little);
      if ((bits >> 29) != 0) _invalid();
      image = ((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1);
    }
    offset = start + padded;
  }
  if (offset != bytes.length || image == null ||
      image.$1 == 0 || image.$2 == 0 ||
      (canvas != null && canvas != image)) _invalid();
  return image;
}

/// Owner reference images have their own bounded encoded and raster budgets.
(int, int) comicReferenceSize(Uint8List bytes) {
  final (width, height) = comicIntrinsicSize(bytes, maxEncodedBytes: 20 * 1024 * 1024);
  if (width < 1 || height < 1 || width > 4096 || height > 4096 ||
      width * height > 16 * 1024 * 1024) _invalid();
  return (width, height);
}
