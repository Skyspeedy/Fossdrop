// SPDX-License-Identifier: Apache-2.0
import 'dart:io';
import 'dart:isolate';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:zxing2/qrcode.dart';

const platform = MethodChannel('org.fossdrop/files');

class Source {
  const Source(this.path, this.name);
  final String path, name;

  factory Source.local(String path) => Source(path, p.basename(path));
  factory Source.android(Map<Object?, Object?> map) =>
      Source(map['path'] as String, map['name'] as String);
}

Future<Source?> chooseFile() async {
  if (Platform.isAndroid) {
    final source = await platform.invokeMapMethod<Object?, Object?>('pick');
    return source == null ? null : Source.android(source);
  }
  final file = await openFile();
  return file == null ? null : Source(file.path, file.name);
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
  if (file == null) return null;
  final path = file.path;
  return Isolate.run(() {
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
}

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
