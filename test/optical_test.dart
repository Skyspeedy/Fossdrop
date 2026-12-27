// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/optical.dart';

void main() {
  final key = '6a' * 32;
  final alice = 'ab' * 32, bob = 'cd' * 32;

  test(
    'out-of-order carousel recovers a missed frame and authenticates bytes',
    () async {
      final folder = await Directory.systemTemp.createTemp('fossdrop-optical-');
      addTearDown(() => folder.delete(recursive: true));
      final bytes = List.generate(2407, (i) => i % 251);
      final source = await File('${folder.path}/sample').writeAsBytes(bytes);
      final stream = await OpticalStream.prepare(
        source.path,
        'Café.bin',
        key,
        alice,
        bob,
      );
      final received = OpticalCollector();
      expect(received.add('FDO1:invalid'), isFalse);
      for (var index = stream.count - 1; index > 0; index--) {
        expect(received.add(stream.frame(index)), isFalse);
        expect(received.add(stream.frame(index)), isFalse);
      }
      expect(received.done, stream.count - 1);
      await expectLater(received.open(key, alice, bob), throwsFormatException);
      expect(received.add(stream.frame(0)), isTrue);
      final file = await received.open(key, alice, bob);
      expect(file.name, 'Café.bin');
      expect(file.bytes, orderedEquals(bytes));
      await expectLater(received.open(key, bob, alice), throwsException);
      await expectLater(received.open('34' * 32, alice, bob), throwsException);

      final corrupt = OpticalCollector();
      final frame = base64Url.decode(stream.frame(0).substring(5));
      frame[50] ^= 1;
      corrupt.add('FDO1:${base64Url.encode(frame)}');
      for (var i = 1; i < stream.count; i++) {
        corrupt.add(stream.frame(i));
      }
      await expectLater(corrupt.open(key, alice, bob), throwsException);
      await source.writeAsBytes(Uint8List(opticalLimit + 1));
      await expectLater(
        OpticalStream.prepare(source.path, 'sample', key, alice, bob),
        throwsFormatException,
      );
    },
  );

  test(
    'rendered black-and-white and three-channel QR reconstruct one file',
    () async {
      final folder = await Directory.systemTemp.createTemp('fossdrop-pixels-');
      addTearDown(() => folder.delete(recursive: true));
      final bytes = List.generate(1100, (i) => (i * 113 + 45) % 253);
      final source = await File('${folder.path}/sample').writeAsBytes(bytes);
      final stream = await OpticalStream.prepare(
        source.path,
        'sample',
        key,
        alice,
        bob,
      );
      for (final colour in [false, true]) {
        final collector = OpticalCollector();
        final stride = colour ? 3 : 1;
        for (var i = 0; i < stream.count; i += stride) {
          final packets = [
            for (var k = 0; k < stride; k++)
              stream.frame((i + k) % stream.count),
          ];
          final modules = opticalModules(packets);
          const side = 77,
              scale = 6,
              quiet = 4,
              size = (side + 2 * quiet) * scale;
          const row = size + 8, chromaRow = size + 12;
          expect(modules.length, side * side);
          final luma = Uint8List(row * size);
          final cb = Uint8List(chromaRow * (size ~/ 2));
          final cr = Uint8List(chromaRow * (size ~/ 2));
          for (var y = 0; y < size; y++) {
            for (var x = 0; x < size; x++) {
              final mx = x ~/ scale - quiet, my = y ~/ scale - quiet;
              final dot = mx < 0 || my < 0 || mx >= side || my >= side
                  ? 0
                  : modules[my * side + mx];
              final r = dot & 1 == 0 ? 255 : 0;
              final g = dot & 2 == 0 ? 255 : 0;
              final b = dot & 4 == 0 ? 255 : 0;
              luma[y * row + x] = 16 + ((66 * r + 129 * g + 25 * b + 128) >> 8);
              if (x.isEven && y.isEven) {
                final at = (y ~/ 2) * chromaRow + x;
                cb[at] = 128 + ((-38 * r - 74 * g + 112 * b + 128) >> 8);
                cr[at] = 128 + ((112 * r - 94 * g - 18 * b + 128) >> 8);
              }
            }
          }
          final decoded = decodeOpticalImage(size, size, [
            (bytes: luma, row: row, pixel: 1),
            (bytes: cb, row: chromaRow, pixel: 2),
            (bytes: cr, row: chromaRow, pixel: 2),
          ], colour);
          expect(decoded, unorderedEquals(packets.toSet()));
          for (final packet in decoded) {
            collector.add(packet);
          }
        }
        expect(
          (await collector.open(key, alice, bob)).bytes,
          orderedEquals(bytes),
        );
      }
    },
  );
}
