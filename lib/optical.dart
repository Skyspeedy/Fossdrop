// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:qr/qr.dart';
import 'package:zxing2/qrcode.dart' as zx;

const opticalLimit = 128 * 1024;
const opticalLifetime = Duration(minutes: 5);
const _prefix = 'FDO1:';
// Version 15-M still fits this 280-byte payload with the packet envelope.
// Larger frames reduce the number of camera reads without making the QR denser.
const _block = 280;
const _header = 14; // 8-byte stream ID, 2-byte block index, 4-byte payload size
const _payloadLimit = opticalLimit + 2048;
const _payloadMinimum = 2;

class OpticalStream {
  OpticalStream._(this._payload, this._id, this.expires);
  final Uint8List _payload;
  final Uint8List _id;
  final DateTime expires;
  int get count => (_payload.length + _block - 1) ~/ _block;

  static Future<OpticalStream> prepare(String path, String name) async {
    final input = await File(path).open();
    final Uint8List bytes;
    try {
      final buffer = Uint8List(opticalLimit + 1);
      var length = 0;
      while (length < buffer.length) {
        final count = await input.readInto(buffer, length);
        if (count == 0) break;
        length += count;
      }
      bytes = Uint8List.sublistView(buffer, 0, length);
    } finally {
      await input.close();
    }
    if (bytes.length > opticalLimit) {
      throw const FormatException(
        'Optical sharing supports files up to 128 KiB.',
      );
    }
    final created = DateTime.now();
    final expires = created.add(opticalLifetime);
    final metadata = utf8.encode(
      jsonEncode({
        'name': name,
        'sum': hash.sha256.convert(bytes).toString(),
        'time': created.millisecondsSinceEpoch,
      }),
    );
    if (metadata.length > 1024)
      throw const FormatException('File name too long.');
    final payload = Uint8List(2 + metadata.length + bytes.length);
    ByteData.sublistView(payload).setUint16(0, metadata.length);
    payload.setAll(2, metadata);
    payload.setAll(2 + metadata.length, bytes);
    final id = Uint8List.fromList(
      List.generate(8, (_) => Random.secure().nextInt(256)),
    );
    return OpticalStream._(payload, id, expires);
  }

  String frame(int index) {
    RangeError.checkValueInInterval(index, 0, count - 1, 'index');
    final packet = Uint8List(_header + _block);
    final header = ByteData.sublistView(packet);
    packet.setRange(0, 8, _id);
    header.setUint16(8, index);
    header.setUint32(10, _payload.length);
    final offset = index * _block;
    packet.setRange(
      _header,
      _header + min(_block, _payload.length - offset),
      _payload,
      offset,
    );
    return '$_prefix${base64Url.encode(packet)}';
  }
}

class OpticalFile {
  OpticalFile._(this.id, this.name, List<int> bytes, this.expires)
    : bytes = List.unmodifiable(bytes);
  final String id, name;
  final List<int> bytes;
  final DateTime expires;
}

/// A bounded carousel: missed chunks come round again and duplicates do no work.
class OpticalCollector {
  Uint8List? _payload, _seen;
  List<int>? _id;
  int? _blockSize;
  int done = 0;
  int get total => _seen?.length ?? 0;

  bool add(String text) {
    if (!text.startsWith(_prefix) || text.length != _prefix.length + 392)
      return false;
    final Uint8List data;
    try {
      data = base64Url.decode(text.substring(_prefix.length));
    } on FormatException {
      return false;
    }
    final block = data.length - _header;
    if (block != _block) return false;
    final header = ByteData.sublistView(data);
    final index = header.getUint16(8);
    final size = header.getUint32(10);
    final count = (size + block - 1) ~/ block;
    if (size < _payloadMinimum || size > _payloadLimit || index >= count)
      return false;
    _id ??= data.sublist(0, 8);
    _payload ??= Uint8List(size);
    _seen ??= Uint8List(count);
    _blockSize ??= block;
    if (_payload!.length != size || _blockSize != block || _seen![index] != 0)
      return false;
    for (var i = 0; i < 8; i++) {
      if (_id![i] != data[i]) return false;
    }
    final offset = index * block;
    _payload!.setRange(offset, min(offset + block, size), data, _header);
    _seen![index] = 1;
    return ++done == count;
  }

  Future<OpticalFile> open() async {
    final payload = _payload;
    if (payload == null || done != total)
      throw const FormatException('Incomplete file.');
    final plain = payload;
    if (plain.length < 2) throw const FormatException('Incorrect file header.');
    final length = (plain[0] << 8) + plain[1];
    if (length > 1024 ||
        length + 2 > plain.length ||
        plain.length - length - 2 > opticalLimit) {
      throw const FormatException('Incorrect file size.');
    }
    final metadata = jsonDecode(
      utf8.decode(plain.sublist(2, length + 2)),
    ) as Map<String, dynamic>;
    final bytes = plain.sublist(length + 2);
    final timestamp = DateTime.fromMillisecondsSinceEpoch(
      metadata['time'] as int,
    );
    final expires = timestamp.add(opticalLifetime);
    final now = DateTime.now();
    if (expires.isBefore(now) ||
        timestamp.isAfter(now.add(const Duration(minutes: 2)))) {
      throw const FormatException(
        'Transfer expired. Start again and check both clocks.',
      );
    }
    if (metadata['sum'] != hash.sha256.convert(bytes).toString()) {
      throw const FormatException('Checksum did not match.');
    }
    return OpticalFile._(
      base64Url.encode(_id!),
      metadata['name'] as String,
      bytes,
      expires,
    );
  }
}

/// The same version, ECC level and mask keep finder and timing patterns aligned.
/// Each bit of a module denotes a dark red, green or blue channel.
Uint8List opticalModules(List<String> frames) {
  assert(frames.length == 1 || frames.length == 3);
  final layers = frames.map((frame) {
    final code = QrCode(15, QrErrorCorrectLevel.M)..addData(frame);
    return QrImage.withMaskPattern(code, 3);
  }).toList();
  final side = layers.first.moduleCount;
  return Uint8List.fromList([
    for (var row = 0; row < side; row++)
      for (var col = 0; col < side; col++)
        if (layers.length == 1)
          layers.first.isDark(row, col) ? 7 : 0
        else
          (layers[0].isDark(row, col) ? 1 : 0) |
              (layers[1].isDark(row, col) ? 2 : 0) |
              (layers[2].isDark(row, col) ? 4 : 0),
  ]);
}

// Keep isolate closures away from widgets and camera/plugin objects.
Future<Uint8List> renderOpticalFrame(List<String> frames) =>
    Isolate.run(() => opticalModules(frames));

typedef OpticalPlane = ({Uint8List bytes, int row, int pixel});

Future<List<String>> readOpticalFrame(
  int width,
  int height,
  List<OpticalPlane> planes,
  bool colour,
) => Isolate.run(() => decodeOpticalImage(width, height, planes, colour));

/// One central, resolution-limited image per decode. The camera caller drops
/// incoming frames while this runs. Read green first; luma handles monochrome.
List<String> decodeOpticalImage(
  int width,
  int height,
  List<OpticalPlane> planes,
  bool colour,
) {
  if (planes.isEmpty || width < 32 || height < 32) return const [];
  final side = min(width, height);
  final step = max(1, (side + 719) ~/ 720);
  final size = side ~/ step;
  final left = (width - side) ~/ 2, top = (height - side) ~/ 2;
  final channels = colour && planes.length == 3;
  final greys = Int8List(size * size);
  final red = channels ? Int8List(size * size) : null;
  final green = channels ? Int8List(size * size) : null;
  final blue = channels ? Int8List(size * size) : null;
  int read(OpticalPlane plane, int x, int y) =>
      plane.bytes[y * plane.row + x * plane.pixel];
  try {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final sx = left + x * step, sy = top + y * step;
        final index = y * size + x;
        final luma = read(planes[0], sx, sy);
        greys[index] = luma;
        if (!channels) continue;
        final u = read(planes[1], sx ~/ 2, sy ~/ 2) - 128;
        final v = read(planes[2], sx ~/ 2, sy ~/ 2) - 128;
        final l = 298 * (luma - 16);
        red![index] = ((l + 409 * v + 128) >> 8).clamp(0, 255);
        green![index] = ((l - 100 * u - 208 * v + 128) >> 8).clamp(0, 255);
        blue![index] = ((l + 516 * u + 128) >> 8).clamp(0, 255);
      }
    }
  } on RangeError {
    return const [];
  }
  final found = <String>{};
  final pure = zx.DecodeHints()..put(zx.DecodeHintType.pureBarcode);
  for (final pixels in [
    if (channels) ...[green!, red!, blue!],
    greys,
  ]) {
    final source = zx.RGBLuminanceSource.crop(
      pixels,
      size,
      size,
      0,
      0,
      size,
      size,
    );
    final bitmap = zx.BinaryBitmap(zx.HybridBinarizer(source));
    // For a straight-on frame, the bounding box can recover a QR that the
    // perspective detector missed (for example, after a false finder match).
    for (final hints in [null, pure]) {
      try {
        final text = zx.QRCodeReader().decode(bitmap, hints: hints).text;
        if (text.startsWith(_prefix)) {
          found.add(text);
          break;
        }
      } on Exception {
        // An unreadable layer is ordinary packet loss.
      }
    }
  }
  return found.toList();
}
