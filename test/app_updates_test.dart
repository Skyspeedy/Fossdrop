// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:fossdrop/app_updates.dart';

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
    late List<int> target;
    late String sourceSha;
    late String patchName;
    late _Overrides overrides;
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
      overrides = _Overrides((url) {
        requests.add(url.toString());
        final data = url.host == 'api.github.com'
            ? utf8.encode(jsonEncode(json))
            : responses[url.toString()];
        return _Response(data ?? const [], status: data == null ? 404 : 200);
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
                  'abis': ['arm64-v8a'],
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

class _Overrides extends HttpOverrides {
  _Overrides(this.response);
  final _Response Function(Uri) response;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(response);
}

class _Client implements HttpClient {
  _Client(this.response);
  final _Response Function(Uri) response;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(response(url));
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final _Response response;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes, {this.status = 200});
  final List<int> bytes;
  final int status;
  @override
  int get statusCode => status;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
