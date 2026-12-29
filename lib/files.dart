// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:zxing2/qrcode.dart';

const platform = MethodChannel('org.fossdrop/files');
const maxTextBytes = 64 * 1024;
const maxPreviewImageBytes = 16 * 1024 * 1024;
const _images = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'avif'];

enum ContentKind { file, text, image }

ContentKind kindOf(String name) {
  final suffix = p.extension(name).toLowerCase();
  if (suffix == '.txt') return ContentKind.text;
  if (_images.any((ext) => suffix == '.$ext')) return ContentKind.image;
  return ContentKind.file;
}

String? textError(String? value) {
  if (value == null || value.trim().isEmpty) return 'Enter text first.';
  if (utf8.encode(value).length > maxTextBytes)
    return 'Use up to 64 KiB of UTF-8 text.';
  return null;
}

class Source {
  const Source(this.path, this.name) : _draft = false;
  const Source._text(this.path) : name = 'Shared text.txt', _draft = true;
  final String path, name;
  final bool _draft;
  ContentKind get kind => kindOf(name);

  static Future<Source> text(Directory drafts, String value) async {
    final error = textError(value);
    if (error != null) throw FormatException(error);
    await drafts.create(recursive: true);
    final folder = await drafts.createTemp('text-');
    try {
      final file = File(p.join(folder.path, 'draft'));
      await file.writeAsBytes(utf8.encode(value));
      return Source._text(file.path);
    } catch (_) {
      await folder.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> discardDraft() async {
    if (!_draft) return;
    try {
      await File(path).parent.delete(recursive: true);
    } on FileSystemException {
      // Retried when the next session starts.
    }
  }

  Future<String> readText() async {
    final input = await File(path).open();
    try {
      final data = await input.read(maxTextBytes + 1);
      if (data.length > maxTextBytes)
        throw const FormatException('Text too large');
      return utf8.decode(data);
    } finally {
      await input.close();
    }
  }

  factory Source.local(String path) => Source(path, p.basename(path));
  factory Source.android(Map<Object?, Object?> map) =>
      Source(map['path'] as String, map['name'] as String);
}

Future<Source?> chooseFile({
  bool images = false,
  bool photoPicker = false,
}) async {
  if (Platform.isAndroid) {
    final source = await platform.invokeMapMethod<Object?, Object?>('pick', {
      'images': images,
      if (photoPicker) 'photoPicker': true,
    });
    return source == null ? null : Source.android(source);
  }
  final file = await openFile(
    acceptedTypeGroups: [
      if (images) const XTypeGroup(label: 'Images', extensions: _images),
    ],
  );
  return file == null ? null : Source(file.path, file.name);
}

Future<(ui.ImmutableBuffer, bool)> _previewBuffer(String path) async {
  final file = await File(path).open();
  try {
    final size = await file.length();
    if (size > maxPreviewImageBytes) throw const FormatException();
    final data = await file.read(size + 1);
    if (data.length != size || size < 8) throw const FormatException();
    final jpeg = data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff;
    const png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    if (!jpeg && !png.asMap().entries.every((e) => data[e.key] == e.value)) {
      throw const FormatException();
    }
    return (await ui.ImmutableBuffer.fromUint8List(data), jpeg);
  } finally {
    await file.close();
  }
}

// Let Flutter decode directly to the preview size where supported. PNG can
// require a full-sized decode, so give it a lower pixel budget than JPEG.
// The caller owns the returned image; it is never put into the image cache.
Future<ui.Image> previewImage(String path) async {
  final (buffer, jpeg) = await _previewBuffer(path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    final info = descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = info.width, height = info.height;
    if (width <= 0 ||
        height <= 0 ||
        width > 16384 ||
        height > 16384 ||
        width * height > (jpeg ? 16000000 : 8000000)) {
      throw const FormatException();
    }
    final scale = math.min(1.0, 1024 / math.max(width, height));
    codec = await info.instantiateCodec(
      targetWidth: math.max(1, (width * scale).round()),
      targetHeight: math.max(1, (height * scale).round()),
    );
    if (codec.frameCount != 1) throw const FormatException();
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

Future<bool> exportFile(Source file) async {
  if (Platform.isAndroid) {
    return await platform.invokeMethod<bool>('save', {
          'path': file.path,
          'name': file.name,
        }) ??
        false;
  }
  final location = await getSaveLocation(suggestedName: file.name);
  if (location == null) return false;
  if (!p.equals(file.path, location.path))
    await File(file.path).copy(location.path);
  return true;
}

Future<String?> scanCode() async {
  if (Platform.isAndroid) return platform.invokeMethod<String>('scan');
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'QR image', extensions: ['png', 'jpg', 'jpeg']),
    ],
  );
  return file == null ? null : await decodeQrImage(file.path);
}

Future<String> decodeQrImage(String path) => Isolate.run(() {
  final source = File(path);
  if (source.lengthSync() > 8 * 1024 * 1024)
    throw const FormatException('QR image too large.');
  final bytes = source.readAsBytesSync();
  final decoder = image.findDecoderForData(bytes);
  final info = decoder?.startDecode(bytes);
  if (info == null || info.width * info.height > 16000000) {
    throw const FormatException('Choose a smaller PNG or JPEG.');
  }
  final frame = decoder!.decodeFrame(0)!;
  final pixels = frame
      .convert(numChannels: 4)
      .getBytes(order: image.ChannelOrder.rgba);
  final luminance = RGBLuminanceSource(
    frame.width,
    frame.height,
    pixels.buffer.asInt32List(),
  );
  return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(luminance))).text;
});

String fileSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 || value >= 100 ? 0 : 1)} ${units[unit]}';
}
