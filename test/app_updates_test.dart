// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/app_updates.dart';

void main() {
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
}
