// SPDX-License-Identifier: Apache-2.0
// A separate debug entry point: force-stopping it cannot interrupt flutter test.
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:fossdrop/app_updates.dart';

import 'update_http.dart';

Future<void> main() async {
  runApp(const SizedBox.shrink());
  const channel = MethodChannel('org.fossdrop/updates');
  final info = (await channel.invokeMapMethod<String, Object>('info'))!;
  final installed = info['version'] as int;
  final version = installed + 1;
  const block = 64 * 1024;
  final payload = List<int>.filled(2 * block, 0x5a);
  final sha = sha256.convert(payload).toString();
  final apk = File(
    (await channel.invokeMethod<String>('path', {
      'version': version,
      'sha': sha,
    }))!,
  );
  // The path call is queued after native startup cleanup. Never initiate a
  // second download or explicitly request cleanup on the cold launch.
  final state = File('${apk.parent.parent.path}/interrupt-state');
  if (await state.exists()) {
    await state.writeAsString('reopened');
    return;
  }

  final name = 'fossdrop-android-$version.apk';
  final url =
      'https://github.com/Skyspeedy/Fossdrop/releases/download/v-interrupt/$name';
  final release = AndroidRelease.fromGitHub({
    'tag_name': 'v-interrupt',
    'draft': false,
    'prerelease': false,
    'assets': [
      {
        'name': name,
        'size': payload.length,
        'digest': 'sha256:$sha',
        'browser_download_url': url,
      },
    ],
  }, installed)!;

  Stream<List<int>> paused() async* {
    yield payload.sublist(0, block);
    // The CI driver stops this process mid-stream.
    await Completer<void>().future;
  }

  final network = UpdateNetwork((uri) {
    if (uri.toString() != url) throw StateError('Unexpected request: $uri');
    return UpdateResponse(paused(), payload.length);
  });
  await HttpOverrides.runZoned(
    () => AndroidUpdates().download(release, (progress) {
      if (progress == 0.5) state.writeAsStringSync('downloading', flush: true);
    }),
    createHttpClient: network.createHttpClient,
  );
}
