// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const maxUpdateBytes = 256 * 1024 * 1024;
const _magic = [70, 68, 65, 80, 75, 49, 0, 10]; // FDAPK1\0\n

/// A bounded copy/literal patch. Neither the installed APK nor its signature is
/// modified. The output must match the exact, already-signed release APK.
Future<void> applyApkPatch({
  required File base,
  required File patch,
  required File output,
  required int size,
  required String sha,
  required String baseSha,
  void Function()? checkCancelled,
}) async {
  if (size <= 0 ||
      size > maxUpdateBytes ||
      await base.length() > maxUpdateBytes ||
      await patch.length() > maxUpdateBytes ||
      base.absolute.path == output.absolute.path) {
    throw const FormatException('Invalid APK patch bounds.');
  }
  checkCancelled?.call();
  final baseDigest = _HashOutput();
  final baseHash = sha256.startChunkedConversion(baseDigest);
  try {
    await for (final block in base.openRead()) {
      checkCancelled?.call();
      baseHash.add(block);
    }
  } finally {
    baseHash.close();
  }
  if (baseDigest.value.toString() != baseSha) {
    throw const FormatException('The installed APK does not match this patch.');
  }
  // Deflate can expand one input block considerably. Feed at most 1 KiB at a
  // time rather than allowing a 64 KiB compressed read to allocate ~64 MiB.
  final reader = _PatchReader(
    gzip.decoder.bind(_smallBlocks(patch)),
    size + 1024 * 1024,
  );
  RandomAccessFile? source, destination;
  var complete = false;
  try {
    final header = await reader.read(80);
    if (!_equal(header.sublist(0, 8), _magic) ||
        _u32(header, 8) != await base.length() ||
        _u32(header, 12) != size ||
        _hex(header.sublist(16, 48)) != baseSha ||
        _hex(header.sublist(48, 80)) != sha) {
      throw const FormatException('APK patch header mismatch.');
    }
    source = await base.open();
    destination = await output.open(mode: FileMode.write);
    final digest = _HashOutput();
    final hash = sha256.startChunkedConversion(digest);
    var written = 0, instructions = 0;
    try {
      while (true) {
        checkCancelled?.call();
        final op = (await reader.read(1)).single;
        if (op == 255) break;
        if (++instructions > 65536 || (op != 0 && op != 1)) {
          throw const FormatException('Invalid APK patch instruction.');
        }
        final offset = op == 0 ? _u32(await reader.read(4), 0) : 0;
        final length = _u32(await reader.read(4), 0);
        if (length <= 0 ||
            length > 256 * 1024 ||
            written + length > size ||
            (op == 0 && offset + length > await source.length())) {
          throw const FormatException('APK patch exceeds its bounds.');
        }
        List<int> data;
        if (op == 0) {
          await source.setPosition(offset);
          data = await source.read(length);
          if (data.length != length)
            throw const FormatException('Short APK read.');
        } else {
          data = await reader.read(length);
        }
        await destination.writeFrom(data);
        hash.add(data);
        written += length;
      }
    } finally {
      hash.close();
    }
    if (written != size ||
        digest.value.toString() != sha ||
        !await reader.atEnd()) {
      throw const FormatException(
        'Reconstructed APK failed SHA-256 validation.',
      );
    }
    checkCancelled?.call();
    complete = true;
  } finally {
    await source?.close();
    await destination?.close();
    await reader.close();
    if (!complete && await output.exists()) await output.delete();
  }
}

Stream<List<int>> _smallBlocks(File file) async* {
  await for (final block in file.openRead()) {
    for (var i = 0; i < block.length; i += 1024) {
      yield block.sublist(i, (i + 1024).clamp(0, block.length));
    }
  }
}

class _PatchReader {
  _PatchReader(Stream<List<int>> stream, this.limit)
    : _stream = StreamIterator(stream);
  final StreamIterator<List<int>> _stream;
  final int limit;
  List<int> _block = const [];
  int _offset = 0, _total = 0;

  Future<bool> _next() async {
    while (_offset == _block.length) {
      if (!await _stream.moveNext()) return false;
      _block = _stream.current;
      _offset = 0;
      _total += _block.length;
      if (_total > limit || _block.length > 2 * 1024 * 1024) {
        throw const FormatException('APK patch expands beyond its limit.');
      }
    }
    return true;
  }

  Future<Uint8List> read(int length) async {
    final data = Uint8List(length);
    var position = 0;
    while (position < length) {
      if (!await _next()) throw const FormatException('Truncated APK patch.');
      final count = (length - position).clamp(0, _block.length - _offset);
      data.setRange(position, position + count, _block, _offset);
      position += count;
      _offset += count;
    }
    return data;
  }

  Future<bool> atEnd() async => !await _next();
  Future<void> close() => _stream.cancel();
}

int _u32(Uint8List data, int offset) =>
    ByteData.sublistView(data).getUint32(offset, Endian.big);
String _hex(List<int> data) =>
    data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
bool _equal(List<int> a, List<int> b) =>
    a.length == b.length &&
    List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);

class _HashOutput implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
