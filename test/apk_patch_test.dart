// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/apk_patch.dart';

void main() {
  late Directory dir;
  late File base, patch, output;
  final before = utf8.encode('already installed signed APK bytes');
  final after = [
    ...before.sublist(0, 10),
    ...utf8.encode('new signed APK bytes'),
  ];
  String hash(List<int> data) => sha256.convert(data).toString();
  List<int> u32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
  List<int> payload({List<int>? instructions}) => [
    ...[70, 68, 65, 80, 75, 49, 0, 10],
    ...u32(before.length),
    ...u32(after.length),
    ...sha256.convert(before).bytes,
    ...sha256.convert(after).bytes,
    ...?instructions,
    if (instructions == null) ...[
      0,
      ...u32(0),
      ...u32(10),
      1,
      ...u32(after.length - 10),
      ...after.sublist(10),
      255,
    ],
  ];
  Future<void> apply({
    String? sourceHash,
    String? targetHash,
    void Function()? cancel,
  }) => applyApkPatch(
    base: base,
    patch: patch,
    output: output,
    size: after.length,
    sha: targetHash ?? hash(after),
    baseSha: sourceHash ?? hash(before),
    checkCancelled: cancel,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fossdrop-patch-test-');
    base = await File('${dir.path}/base.apk').writeAsBytes(before);
    patch = await File('${dir.path}/delta.fdpatch')
        .writeAsBytes(gzip.encode(payload()));
    output = File('${dir.path}/new.apk');
  });
  tearDown(() => dir.delete(recursive: true));

  test(
    'copy and literal reconstruct the signed bytes without modifying base',
    () async {
      await apply();
      expect(await output.readAsBytes(), after);
      expect(await base.readAsBytes(), before);
    },
  );
  test('wrong base and target hashes are rejected', () async {
    await expectLater(apply(sourceHash: '0' * 64), throwsFormatException);
    await expectLater(apply(targetHash: '0' * 64), throwsFormatException);
    expect(await output.exists(), isFalse);
  });
  test(
    'invalid op, copy bounds, output size, trailing and truncated data fail',
    () async {
      for (final instructions in [
        [9, 255],
        [0, ...u32(before.length), ...u32(10), 255],
        [1, ...u32(after.length + 1), 255],
        [0, ...u32(0), ...u32(0), 255],
        [255],
        [1, ...u32(after.length), ...after, 255, 42],
        [1, ...u32(after.length), ...List.filled(after.length, 42), 255],
        [1, ...u32(after.length), 1],
      ]) {
        await patch.writeAsBytes(
          gzip.encode(payload(instructions: instructions)),
        );
        await expectLater(apply(), throwsFormatException);
        expect(await output.exists(), isFalse);
      }
    },
  );
  test('cancellation deletes incomplete output', () async {
    var checks = 0;
    await expectLater(
      apply(
        cancel: () {
          if (++checks == 4) throw StateError('cancelled');
        },
      ),
      throwsStateError,
    );
    expect(await output.exists(), isFalse);
    expect(await base.readAsBytes(), before);
  });
  test('Python producer interoperates with Dart decoder', () async {
    final repo = Directory.current.path;
    final result = await Process.run(
      Platform.isWindows ? 'python' : 'python3',
      [
        '-c',
        'import sys; sys.path.insert(0, sys.argv[1]); import apk_patch; '
            'apk_patch.create(*sys.argv[2:])',
        '$repo/tool',
        base.path,
        (await File('${dir.path}/target.apk').writeAsBytes(after)).path,
        patch.path,
      ],
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    await apply();
    expect(await output.readAsBytes(), after);
  });

  if (const bool.fromEnvironment('FOSSDROP_RELEASE_PATCH_TEST')) {
    test(
      'release patches reconstruct the exact signed full and ABI APKs',
      () async {
        final root = Directory.current.path;
        final report = jsonDecode(
          await File('$root/build/android-update/download-sizes.json')
              .readAsString(),
        ) as Map;
        final patches = report['patches'] as List;
        expect(patches, isNotEmpty);
        for (final item in patches.cast<Map>()) {
          final bases = Directory('$root/build/update-base')
              .listSync()
              .whereType<File>();
          File? source;
          for (final file in bases) {
            if ((await sha256.bind(file.openRead()).first).toString() ==
                item['baseSha256']) {
              source = file;
              break;
            }
          }
          expect(source, isNotNull, reason: item['name'] as String);
          final target = (report['apks'] as List).cast<Map>().singleWhere(
            (a) => a['version'] == item['to'] && a['abi'] == item['abi'],
          );
          await applyApkPatch(
            base: source!,
            patch: File('$root/build/android-update/${item['name']}'),
            output: output,
            size: target['size'] as int,
            sha: target['sha256'] as String,
            baseSha: item['baseSha256'] as String,
          );
          expect(
            (await sha256.bind(output.openRead()).first).toString(),
            target['sha256'],
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }
}
