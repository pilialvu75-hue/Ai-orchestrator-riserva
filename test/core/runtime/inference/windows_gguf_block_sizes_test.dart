import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_orchestrator/native/runtime/windows/windows_gguf_block_sizes.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List fixture({int secondOffset = 160, int secondType = 12,
    String secondName = 'blk.1.weight', bool split = false,
    List<(String, int, int)> splitMetadata = const []}) {
  final b = BytesBuilder();
  void u16(int n) => b.add((ByteData(2)..setUint16(0, n, Endian.little)).buffer.asUint8List());
  void i32(int n) => b.add((ByteData(4)..setInt32(0, n, Endian.little)).buffer.asUint8List());
  void u32(int n) => b.add((ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List());
  void u64(int n) => b.add((ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List());
  void string(String s) {
    final bytes = utf8.encode(s);
    u64(bytes.length);
    b.add(bytes);
  }
  b.add(ascii.encode('GGUF'));
  u32(3);
  u64(2);
  u64((split ? 3 : 2) + splitMetadata.length);
  string('general.architecture'); u32(8); string('qwen3');
  string('qwen3.block_count'); u32(4); u32(2);
  if (split) {
    string('split.count'); u32(4); u32(2);
  }
  for (final (key, type, value) in splitMetadata) {
    string(key); u32(type);
    if (type == 2) {
      u16(value);
    } else if (type == 5) {
      i32(value);
    } else {
      u32(value);
    }
  }
  void tensor(String name, int type, int offset) {
    string(name); u32(1); u64(256); u32(type); u64(offset);
  }
  tensor('blk.0.weight', 12, 0);
  tensor(secondName, secondType, secondOffset);
  final padding = (32 - b.length % 32) % 32;
  b.add(Uint8List(padding + 320));
  return b.takeBytes();
}

const mergedMetadata = <(String, int, int)>[
  ('split.no', 2, 0), ('split.count', 2, 0), ('split.tensors.count', 5, 2),
];

void main() {
  test('canonical llama.cpp merged single-file metadata is not a shard', () {
    for (final fields in [mergedMetadata, mergedMetadata.reversed.toList()]) {
      final bytes = fixture(splitMetadata: fields);
      final result = WindowsGgufBlockSizes.parse(bytes, bytes.length)!;
      expect(result.modelBytes, bytes.length);
      expect(result.blockBytes, [144, 144]);
    }
  });

  test('sharded, incomplete, contradictory and unknown split metadata fails closed', () {
    for (final (fields, expected) in [
      ([mergedMetadata[0], ('split.count', 2, 2), mergedMetadata[2]], 'split_model'),
      ([mergedMetadata[0], ('split.count', 2, 1), mergedMetadata[2]], 'split_model'),
      ([('split.no', 2, 1), mergedMetadata[1], mergedMetadata[2]], 'split_metadata_invalid'),
      ([mergedMetadata[0], mergedMetadata[1], ('split.tensors.count', 5, 3)], 'split_metadata_invalid'),
      ([mergedMetadata[0], mergedMetadata[1], ('split.tensors.count', 5, -1)], 'split_metadata_invalid'),
      ([mergedMetadata[0], mergedMetadata[1]], 'split_metadata_invalid'),
      ([mergedMetadata[0], mergedMetadata[2]], 'split_metadata_invalid'),
      ([mergedMetadata[1], mergedMetadata[2]], 'split_metadata_invalid'),
      ([('split.no', 4, 0), mergedMetadata[1], mergedMetadata[2]], 'split_metadata_invalid'),
      ([mergedMetadata[0], ('split.count', 4, 0), mergedMetadata[2]], 'split_metadata_invalid'),
      ([mergedMetadata[0], mergedMetadata[1], ('split.tensors.count', 4, 2)], 'split_metadata_invalid'),
      ([...mergedMetadata, ('split.unknown', 4, 0)], 'split_metadata_invalid'),
      ([...mergedMetadata, mergedMetadata[0]], 'duplicate_metadata'),
    ]) {
      final bytes = fixture(splitMetadata: fields);
      String? reason;
      expect(WindowsGgufBlockSizes.parse(bytes, bytes.length,
        onReject: (code) => reason = code), isNull);
      expect(reason, expected);
    }
  });

  test('canonical merge metadata does not relax tensor verification', () {
    for (final bytes in [
      fixture(splitMetadata: mergedMetadata, secondOffset: 32),
      fixture(splitMetadata: mergedMetadata, secondType: 999),
      fixture(splitMetadata: mergedMetadata, secondName: 'output.weight'),
      fixture(splitMetadata: mergedMetadata, secondName: 'blk.0.weight'),
      Uint8List.fromList(fixture(splitMetadata: mergedMetadata).take(100).toList()),
    ]) {
      expect(WindowsGgufBlockSizes.parse(bytes, bytes.length), isNull);
    }
    final bytes = fixture(splitMetadata: mergedMetadata);
    expect(WindowsGgufBlockSizes.parse(bytes.sublist(0, bytes.length - 32), bytes.length - 32), isNull);
  });

  test('unsupported tensor reports a fixed reason rather than generic memory error', () {
    final bytes = fixture(secondType: 999);
    String? reason;
    expect(WindowsGgufBlockSizes.parse(bytes, bytes.length,
      onReject: (code) => reason = code), isNull);
    expect(reason, 'unsupported_tensor_type_999');
  });

  test('reads exact quantized storage bytes, not alignment padding', () {
    final bytes = fixture();
    final result = WindowsGgufBlockSizes.parse(bytes, bytes.length)!;
    expect(result.modelBytes, bytes.length);
    expect(result.blockBytes, [144, 144]);
  });

  test('rejects overlap, unknown type, missing block, split and truncation', () {
    for (final bytes in [
      fixture(secondOffset: 32),
      fixture(secondType: 999),
      fixture(secondName: 'output.weight'),
      fixture(split: true),
      Uint8List.fromList(fixture().take(30).toList()),
    ]) {
      expect(WindowsGgufBlockSizes.parse(bytes, bytes.length), isNull);
    }
    final bytes = fixture();
    expect(WindowsGgufBlockSizes.parse(bytes, bytes.length - 1), isNull);
  });
}
