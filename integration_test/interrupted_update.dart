// SPDX-License-Identifier: Apache-2.0
// A separate debug entry point: force-stopping it cannot interrupt flutter test.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fossdrop/app_updates.dart';
import 'package:fossdrop/update_page.dart';

import 'update_http.dart';

// A separate process for each permission grant: revoking the app op between
// cases can kill the app. The driver leaves the real UpdatePage via Back or
// Cancel update, without ever tapping Open installer.
void _retainedUpdate(File metadata, File fixture) {
  final release = jsonDecode(metadata.readAsStringSync()) as Map;
  final asset = (release['assets'] as List).single as Map;
  final responses = {
    Uri.https('api.github.com', '/repos/Skyspeedy/Fossdrop/releases/latest'):
        metadata,
    Uri.parse(asset['browser_download_url'] as String): fixture,
  };
  HttpOverrides.global = UpdateNetwork((uri) {
    final file = responses.remove(uri);
    if (file == null) throw StateError('Unexpected request: $uri');
    return UpdateResponse(file.openRead(), file.lengthSync());
  });
  runApp(
    MaterialApp(
      home: const Scaffold(body: Center(child: Text('Update page closed'))),
      initialRoute: '/updates',
      routes: {'/updates': (_) => const UpdatePage()},
    ),
  );
}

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
  final metadata = File('${state.parent.path}/retained.json');
  if (await metadata.exists()) {
    _retainedUpdate(metadata, File('${state.parent.path}/retained.apk'));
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
