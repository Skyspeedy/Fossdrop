// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:fossdrop/app_updates.dart';

import '../integration_test/update_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final payload = utf8.encode('synthetic APK payload');

  Map<String, Object> metadata({String? url}) => {
    'tag_name': 'v0.5.1',
    'draft': false,
    'prerelease': false,
    'assets': [
      {
        'name': 'fossdrop-android-1234.apk',
        'size': payload.length,
        'digest': 'sha256:${sha256.convert(payload)}',
        'browser_download_url': url ?? 'https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1234.apk',
      },
    ],
  };

  test('only a newer stable APK for this project is offered', () {
    expect(AndroidRelease.fromGitHub(metadata(), 1233)?.version, 1234);
    expect(AndroidRelease.fromGitHub(metadata(), 1234), isNull);
    expect(AndroidRelease.fromGitHub(metadata(), 1235), isNull);
    for (final invalid in [
      metadata()..['prerelease'] = true,
      metadata(
        url: 'https://github.com.attacker.invalid/download/fossdrop-android-1234.apk',
      ),
      metadata(
        url: 'http://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1234.apk',
      ),
    ]) {
      expect(
        () => AndroidRelease.fromGitHub(invalid, 1233),
        throwsA(isA<UpdateFailure>()),
      );
    }
  });

  test('streamed APK checks exact byte count and digest', () async {
    final dir = await Directory.systemTemp.createTemp('fossdrop-update-test-');
    addTearDown(() => dir.delete(recursive: true));
    final part = File('${dir.path}/update.part');
    final release = AndroidRelease.fromGitHub(metadata(), 1233)!;
    final progress = <double>[];
    await saveVerifiedApk(
      Stream.fromIterable([payload.sublist(0, 5), payload.sublist(5)]),
      part,
      release,
      progress.add,
    );
    expect(await part.readAsBytes(), payload);
    expect(progress.last, 1);
    for (final corrupt in [
      payload.sublist(1),
      [...payload, 0],
      [0, ...payload.sublist(1)],
    ]) {
      await expectLater(
        saveVerifiedApk(Stream.value(corrupt), part, release, (_) {}),
        throwsA(isA<UpdateFailure>()),
      );
    }
  });

  test('prefers a supported standalone ABI; retains universal compatibility', () {
    final json = metadata();
    final full = (json['assets'] as List).single as Map;
    final split = Map<String, Object>.from(full)
      ..['name'] = 'fossdrop-android-1234-arm64-v8a.apk'
      ..['size'] = 9
      ..['browser_download_url'] =
          'https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1234-arm64-v8a.apk';
    (json['assets'] as List).add(split);
    final selected = AndroidRelease.fromGitHub(
      json,
      1233,
      abis: ['arm64-v8a'],
    )!;
    expect(selected.abi, 'arm64-v8a');
    expect(selected.size, 9);
    expect(selected.full.size, payload.length);
    expect(
      AndroidRelease.fromGitHub(json, 1233, abis: ['x86_64'])!.abi,
      isNull,
    );
    expect(
      AndroidRelease.fromGitHub(json, 1233)!.url,
      Uri.parse(full['browser_download_url'] as String),
    );
    split['browser_download_url'] = 'https://attacker.invalid/split.apk';
    expect(
      AndroidRelease.fromGitHub(json, 1233, abis: ['arm64-v8a'])!.abi,
      isNull,
    );
  });

  test('patch selection requires an exact base, valid metadata and a saving', () {
    final json = metadata();
    final source = '1' * 64;
    final patch = {
      'name': 'fossdrop-android-1233-1234-universal-$source.fdpatch',
      'size': 10,
      'digest': 'sha256:${'2' * 64}',
      'browser_download_url':
          'https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1233-1234-universal-$source.fdpatch',
    };
    (json['assets'] as List).add(patch);
    expect(
      AndroidRelease.fromGitHub(json, 1233, sourceSha: source)!.patch,
      isNotNull,
    );
    expect(AndroidRelease.fromGitHub(json, 1233)!.patch, isNull);
    expect(
      AndroidRelease.fromGitHub(json, 1233, sourceSha: '3' * 64)!.patch,
      isNull,
    );
    expect(
      AndroidRelease.fromGitHub(json, 1232, sourceSha: source)!.patch,
      isNull,
    );
    patch['size'] = payload.length;
    expect(
      AndroidRelease.fromGitHub(json, 1233, sourceSha: source)!.patch,
      isNull,
    );
    patch['size'] = 10;
    patch['digest'] = 'sha256:invalid';
    expect(
      AndroidRelease.fromGitHub(json, 1233, sourceSha: source)!.patch,
      isNull,
    );
  });

  group('download orchestration', () {
    const channel = MethodChannel('org.fossdrop/updates');
    late Directory dir;
    late File source;
    late Map<String, Object> json;
    late Map<String, List<int>> responses;
    late List<String> requests;
    late List<String> supportedAbis;
    late List<int> target;
    late String sourceSha;
    late String patchName;
    late UpdateNetwork overrides;
    final disconnect = <String>{};
    const prefix =
        'https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/';
    const splitName = 'fossdrop-android-1234-arm64-v8a.apk';
    Map<String, Object> asset(String name, List<int> data) => {
      'name': name,
      'size': data.length,
      'digest': 'sha256:${sha256.convert(data)}',
      'browser_download_url': '$prefix$name',
    };
    List<int> u32(int value) =>
        (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
    void setPatch(List<int> bytes) {
      final assets = json['assets'] as List;
      assets.removeWhere((a) => (a as Map)['name'] == patchName);
      assets.add(asset(patchName, bytes));
      responses['$prefix$patchName'] = bytes;
    }

    Future<T> network<T>(Future<T> Function() work) => HttpOverrides.runZoned(
      work,
      createHttpClient: overrides.createHttpClient,
    );
    Future<AndroidRelease> check(AndroidUpdates updates) async =>
        (await network<AndroidRelease?>(updates.check))!;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fossdrop-updater-test-');
      final before = utf8.encode('installed signed APK');
      source = await File('${dir.path}/base.apk').writeAsBytes(before);
      sourceSha = sha256.convert(before).toString();
      target = List.generate(30000, (i) => i % 251);
      patchName = 'fossdrop-android-1233-1234-arm64-v8a-$sourceSha.fdpatch';
      json = {
        'tag_name': 'v0.5.1',
        'draft': false,
        'prerelease': false,
        'assets': [
          asset('fossdrop-android-1234.apk', [...target, 1]),
          asset(splitName, target),
        ],
      };
      responses = {'$prefix$splitName': target};
      requests = [];
      supportedAbis = ['arm64-v8a'];
      disconnect.clear();
      overrides = UpdateNetwork((url) {
        requests.add(url.toString());
        final data = url.host == 'api.github.com'
            ? utf8.encode(jsonEncode(json))
            : responses[url.toString()];
        if (data == null) {
          return UpdateResponse(const Stream.empty(), 0, statusCode: 404);
        }
        Stream<List<int>> interrupted() async* {
          yield data.sublist(0, data.length ~/ 2);
          throw const SocketException('Fixture connection lost');
        }

        final stream = disconnect.contains(url.toString())
            ? interrupted()
            : Stream.value(data);
        return UpdateResponse(stream, data.length);
      });
      setPatch(
        gzip.encode([
          70,
          68,
          65,
          80,
          75,
          49,
          0,
          10,
          ...u32(before.length),
          ...u32(target.length),
          ...sha256.convert(before).bytes,
          ...sha256.convert(target).bytes,
          1,
          ...u32(target.length),
          ...target,
          255,
        ]),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final cache = Directory('${dir.path}/updates');
            switch (call.method) {
              case 'info':
                return {
                  'version': 1233,
                  'abis': supportedAbis,
                  'sourcePath': source.path,
                };
              case 'path':
                return '${cache.path}/verified.apk';
              case 'cleanup':
                if (await cache.exists()) await cache.delete(recursive: true);
                return true;
              case 'install':
                throw PlatformException(
                  code: 'install',
                  message: 'test failure',
                );
              default:
                throw StateError(call.method);
            }
          });
    });
    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await dir.delete(recursive: true);
    });

    test(
      'verified patch is used instead of downloading the entire APK',
      () async {
        final updates = AndroidUpdates();
        final release = await check(updates);
        expect(release.patch, isNotNull);
        await network(() => updates.download(release, (_) {}));
        expect(
          await File('${dir.path}/updates/verified.apk').readAsBytes(),
          target,
        );
        expect(requests, contains('$prefix$patchName'));
        expect(requests, isNot(contains('$prefix$splitName')));
      },
    );
    test(
      'a subsequent update selects by installed bytes and Android ABI order',
      () async {
        // A release can have two patches to the same ABI from the same code:
        // one for a universal install and one for the prior standalone APK.
        final bases = await Directory('${dir.path}/bases').create();
        final output = await Directory('${dir.path}/release').create();
        const arm64 = 'arm64-v8a', arm = 'armeabi-v7a', x64 = 'x86_64';
        String name(int code, String abi) =>
            'fossdrop-android-$code${abi == 'universal' ? '' : '-$abi'}.apk';
        final shared = List.generate(65536, (i) => i % 251);
        for (final abi in ['universal', arm64, arm, x64]) {
          for (final (root, version) in [(bases, 1233), (output, 1234)]) {
            await File('${root.path}/${name(version, abi)}')
                .writeAsBytes([...shared, ...utf8.encode('$version $abi')]);
          }
        }
        final result = await Process.run(
          Platform.isWindows ? 'python' : 'python3',
          [
            'tool/android_update_assets.py',
            '--base-dir',
            bases.path,
            '--output',
            output.path,
          ],
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        responses.clear();
        final assets = <Map<String, Object>>[];
        for (final file in output.listSync().whereType<File>()) {
          final filename = file.uri.pathSegments.last;
          if (filename == 'download-sizes.json') continue;
          final bytes = await file.readAsBytes();
          responses['$prefix$filename'] = bytes;
          assets.add(asset(filename, bytes));
        }
        // Four APKs, four patches from universal and three from ABI installs.
        expect(assets, hasLength(11));
        json['assets'] = assets;
        for (final (installed, abis, selected) in [
          ('universal', [arm64, arm], arm64),
          ('universal', [arm], arm),
          ('universal', [x64, arm64], x64),
          (arm64, [arm64, arm], arm64),
          (arm, [arm, arm64], arm),
          (x64, [x64, arm64], x64),
          ('universal', ['unsupported'], 'universal'),
          // An ARMv7 patch exists but the preferred ARM64 APK has no patch
          // for this base. Download just that complete APK, not the ARMv7 one.
          (arm, [arm64, arm], arm64),
        ]) {
          source = File('${bases.path}/${name(1233, installed)}');
          supportedAbis = abis;
          final before = await source.readAsBytes();
          final hash = sha256.convert(before).toString();
          final complete = name(1234, selected);
          final updates = AndroidUpdates();
          requests.clear();
          final release = await check(updates);
          expect(release.apk.name, complete);
          expect(release.sourceSha, hash);
          final expected = installed == arm && selected == arm64
              ? complete
              : 'fossdrop-android-1233-1234-$selected-$hash.fdpatch';
          await network(() => updates.download(release, (_) {}));
          expect(requests, [
            'https://api.github.com/repos/Skyspeedy/Fossdrop/releases/latest',
            '$prefix$expected',
          ]);
          final cached =
              Directory('${dir.path}/updates').listSync().single as File;
          expect(cached.uri.pathSegments.last, 'verified.apk');
          expect(await cached.readAsBytes(), responses['$prefix$complete']);
          expect(await source.readAsBytes(), before);
        }
      },
    );
    test(
      'corrupt, missing, digest-mismatched and wrong-output patches fall back',
      () async {
        for (final failure in [
          'corrupt',
          'missing',
          'digest',
          'output',
          'changed source',
        ]) {
          final original = await source.readAsBytes();
          final originalPatch = responses['$prefix$patchName']!;
          if (failure == 'corrupt') setPatch(gzip.encode([1, 2, 3]));
          if (failure == 'output') {
            final corrupt = gzip.decode(originalPatch);
            corrupt[corrupt.length - 2] ^= 1;
            setPatch(gzip.encode(corrupt));
          }
          final updates = AndroidUpdates();
          final release = await check(updates);
          if (failure == 'missing') responses.remove('$prefix$patchName');
          if (failure == 'digest') {
            final corrupt = [...originalPatch];
            corrupt[corrupt.length - 1] ^= 1;
            responses['$prefix$patchName'] = corrupt;
          }
          if (failure == 'changed source')
            await source.writeAsString('changed');
          final statuses = <String>[];
          await network(
            () => updates.download(release, (_) {}, status: statuses.add),
          );
          expect(
            await File('${dir.path}/updates/verified.apk').readAsBytes(),
            target,
          );
          expect(
            statuses.any((s) => s.contains('complete APK')),
            isTrue,
            reason: failure,
          );
          expect(Directory('${dir.path}/updates').listSync(), hasLength(1));
          await source.writeAsBytes(original);
          setPatch(originalPatch);
        }
      },
    );
    test(
      'cancelled patch never starts fallback and deletes all partial data',
      () async {
        final updates = AndroidUpdates(), token = UpdateCancellation();
        final release = await check(updates);
        await expectLater(
          network(
            () => updates.download(
              release,
              (_) => token.cancel(),
              cancellation: token,
            ),
          ),
          throwsA(isA<UpdateCancelled>()),
        );
        expect(requests, isNot(contains('$prefix$splitName')));
        expect(Directory('${dir.path}/updates').listSync(), isEmpty);
      },
    );
    test('mid-stream failures respect cancellation and allow retry', () async {
      final updates = AndroidUpdates();
      final release = await check(updates);
      final before = await source.readAsBytes();
      final cache = Directory('${dir.path}/updates');
      final patch = '$prefix$patchName', apk = '$prefix$splitName';
      disconnect.addAll([patch, apk]);
      requests.clear();

      // A stream error following a user's cancellation must not start fallback.
      final token = UpdateCancellation();
      await expectLater(
        network(
          () => updates.download(
            release,
            (_) => token.cancel(),
            cancellation: token,
          ),
        ),
        throwsA(isA<UpdateCancelled>()),
      );
      expect(requests, [patch]);
      expect(cache.listSync(), isEmpty);

      // Without cancellation, both responses drop after writing half the file.
      requests.clear();
      final progress = <double>[];
      await expectLater(
        network(() => updates.download(release, progress.add)),
        throwsA(isA<SocketException>()),
      );
      expect(requests, [patch, apk]);
      expect(progress, [
        for (final size in [release.patch!.size, release.size])
          (size ~/ 2) / size,
      ]);
      expect(cache.listSync(), isEmpty);
      expect(await source.readAsBytes(), before);

      // Keep the patch broken. Retry the same offer without another lookup.
      requests.clear();
      disconnect.remove(apk);
      await network(() => updates.download(release, (_) {}));
      expect(requests, [patch, apk]);
      final staged = cache.listSync().single as File;
      expect(staged.uri.pathSegments.last, 'verified.apk');
      expect(await staged.readAsBytes(), target);
      expect(await source.readAsBytes(), before);
    });
    test(
      'failed full download and installer failure remove the cached APK',
      () async {
        setPatch(gzip.encode([1]));
        final updates = AndroidUpdates();
        final release = await check(updates);
        responses['$prefix$splitName'] = [1];
        await expectLater(
          network(() => updates.download(release, (_) {})),
          throwsA(isA<UpdateFailure>()),
        );
        expect(Directory('${dir.path}/updates').listSync(), isEmpty);
        responses['$prefix$splitName'] = target;
        await network(() => updates.download(release, (_) {}));
        await expectLater(
          updates.install(release),
          throwsA(isA<PlatformException>()),
        );
        expect(await Directory('${dir.path}/updates').exists(), isFalse);
      },
    );
  });
}
