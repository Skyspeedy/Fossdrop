// SPDX-License-Identifier: Apache-2.0
// AOSP-only helper. Network responses are local fixtures, but UpdatePage,
// native APK identity checks, Settings and the package installer are real.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fossdrop/app_updates.dart';
import 'package:fossdrop/update_page.dart';

import 'update_http.dart';

const _channel = MethodChannel('org.fossdrop/updates');
const _version = int.fromEnvironment('FOSSDROP_INSTALLER_VERSION');
const _installerSha = String.fromEnvironment('FOSSDROP_INSTALLER_SHA');
final _latest = Uri.https(
  'api.github.com',
  '/repos/Skyspeedy/Fossdrop/releases/latest',
);

Future<File> _updateFile(String sha) async => File(
  (await _channel.invokeMethod<String>('path', {
    'version': _version,
    'sha': sha,
  }))!,
);

// Change one byte in transit, keeping the advertised length and fixture intact.
Stream<List<int>> _damagedPatch(File patch) async* {
  var first = true;
  await for (final block in patch.openRead()) {
    if (first) block[0] ^= 1;
    first = false;
    yield block;
  }
}

extension on WidgetTester {
  Future<void> waitForUpdate(
    bool Function() condition,
    String stage, {
    bool pumpFrames = true,
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > const Duration(seconds: 45)) {
        fail(
          'Timeout at updater stage $stage; lifecycle: '
          '${binding.lifecycleState}; '
          '${widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
        );
      }
      if (pumpFrames && binding.framesEnabled) {
        await pump(const Duration(milliseconds: 100));
      } else {
        // A paused Android Activity does not render Flutter frames.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  Future<void> tapUpdate(String label) async {
    final target = find.text(label);
    await ensureVisible(target);
    await pumpAndSettle();
    await tap(target.hitTestable());
  }
}

Future<void> verifyAndroidInstaller(
  WidgetTester tester,
  Future<void> Function(String) android,
) async {
  const version = _version;
  const size = int.fromEnvironment('FOSSDROP_INSTALLER_SIZE');
  const sha = _installerSha;
  final installed = (await _channel.invokeMapMethod<String, Object>('info'))!;
  expect(version, greaterThan(installed['version'] as int));
  final apk = await _updateFile(sha);
  // This copy is outside cache/updates so cleanup cannot remove the fixture.
  final prefix = '${apk.parent.parent.path}/installer-fixture';
  final fixture = File('$prefix.apk');
  final patchedMetadata = File('$prefix.json');
  final patch = File('$prefix.fdpatch');
  await android('updater-fixture');
  expect(await fixture.length(), size);
  expect((await sha256.bind(fixture.openRead()).first).toString(), sha);
  debugPrint('Android updater: verified $size-byte test fixture for $version');

  // Use an otherwise valid matching-key APK to isolate Android's final
  // digest and version checks. Neither rejection may require Dart cleanup.
  final otherSha = '${sha[0] == '0' ? '1' : '0'}${sha.substring(1)}';
  for (final (expectedVersion, expectedSha) in [
    (version, otherSha),
    (version + 1, sha),
  ]) {
    final args = {'version': expectedVersion, 'sha': expectedSha};
    final path = (await _channel.invokeMethod<String>('path', args))!;
    final staged = File(path);
    await staged.parent.create(recursive: true);
    expect(staged.parent.listSync(), isEmpty);
    await fixture.copy(path);
    expect(await _channel.invokeMethod<bool>('exists', args), isTrue);
    await expectLater(
      _channel.invokeMethod<bool>('install', args),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'identity',
        ),
      ),
    );
    expect(staged.parent.listSync(), isEmpty);
  }
  debugPrint(
    'Android updater: native digest and version mismatches each removed the matching-key APK before Settings',
  );

  final name = 'fossdrop-android-$version.apk';
  const tag = 'v-installer-fixture';
  final url = Uri.parse(
    'https://github.com/Skyspeedy/Fossdrop/releases/download/$tag/$name',
  );
  final metadata = utf8.encode(
    jsonEncode({
      'tag_name': tag,
      'draft': false,
      'prerelease': false,
      'assets': [
        {
          'name': name,
          'size': size,
          'digest': 'sha256:$sha',
          'browser_download_url': url.toString(),
        },
      ],
    }),
  );
  var downloads = 0, patchDownloads = 0;
  var offerPatch = false, damagePatch = false;
  final requests = <Uri>[];

  bool ready(String label) {
    final buttons = find.widgetWithText(FilledButton, label).evaluate();
    return buttons.length == 1 &&
        (buttons.single.widget as FilledButton).onPressed != null;
  }

  // A timed pump queued while resumed can deadlock if Android takes focus
  // before the frame is drawn. The installer dialog can leave us inactive
  // rather than fully paused; the host checks the actual system UI in both cases.
  Future<void> leaving({bool dialog = false}) => tester.waitForUpdate(
    () =>
        tester.binding.lifecycleState == AppLifecycleState.paused ||
        (dialog && tester.binding.lifecycleState == AppLifecycleState.inactive),
    'leaving for Android ${dialog ? 'installer' : 'Settings'}',
    pumpFrames: false,
  );
  Future<void> returned(String button) async {
    await tester.waitForUpdate(
      () => tester.binding.lifecycleState == AppLifecycleState.resumed,
      'resuming FossDrop',
      pumpFrames: false,
    );
    // Don't match the stale button from the last frame before leaving the app.
    await tester.pump();
    await tester.waitForUpdate(() => ready(button), 'returning to $button');
  }

  Future<void> visitSettings(String stage, String button) async {
    await tester.tapUpdate('Download and install');
    // Start the driver during the download, while FossDrop can still open the
    // control socket. It waits for the real Settings switch before responding.
    await Future.wait([android(stage), leaving()]);
    await returned(button);
  }

  Future<void> cancelInstaller(
    String route,
    String button,
    int expectedPatches, {
    int expectedDownloads = 2,
  }) async {
    await tester.tapUpdate(button);
    await Future.wait([
      android('updater-installer-$route-open'),
      leaving(dialog: true),
    ]);
    // Never remove the FileProvider backing file while Android is reading it.
    expect(await _channel.invokeMethod<bool>('cleanup'), isFalse);
    expect(await apk.exists(), isTrue);
    expect(await apk.length(), size);
    expect((await sha256.bind(apk.openRead()).first).toString(), sha);
    expect(apk.parent.listSync().map((file) => file.path), [apk.path]);
    expect(downloads, expectedDownloads, reason: 'Unexpected APK request');
    expect(patchDownloads, expectedPatches);
    await android('updater-installer-$route-cancel');
    await returned('Download and install');
    expect(await apk.exists(), isFalse);
    expect(apk.parent.listSync(), isEmpty);
    expect(find.text('Open installer'), findsNothing);
    expect(
      find.text('Installer closed. The downloaded APK has been removed.'),
      findsOneWidget,
    );
    final after = (await _channel.invokeMapMethod<String, Object>('info'))!;
    expect(
      after['version'],
      installed['version'],
      reason: 'Installer was cancelled, not confirmed',
    );
    debugPrint(
      'AOSP installer $route: protected URI, Cancel returned, cache empty, '
      'installed version unchanged; cumulative downloads: $downloads APK, '
      '$patchDownloads patch',
    );
  }

  final previous = HttpOverrides.current;
  // Keep Flutter's binding and widgets in the same zone. Use fixture HTTP for
  // this test only, with the real native channel and installer.
  HttpOverrides.global = UpdateNetwork((requested) {
    requests.add(requested);
    if (requested == _latest) {
      if (offerPatch) {
        return UpdateResponse(
          patchedMetadata.openRead(),
          patchedMetadata.lengthSync(),
        );
      }
      return UpdateResponse(Stream.value(metadata), metadata.length);
    }
    if (offerPatch && requested.path.endsWith('.fdpatch')) {
      patchDownloads++;
      final bytes = damagePatch ? _damagedPatch(patch) : patch.openRead();
      return UpdateResponse(bytes, patch.lengthSync());
    }
    if (requested == url ||
        (offerPatch && requested.pathSegments.last == name)) {
      downloads++;
      debugPrint('Android updater: starting fixture download $downloads');
      return UpdateResponse(fixture.openRead(), size);
    }
    throw StateError('Unexpected updater test request: $requested');
  });
  try {
    await tester.pumpWidget(const MaterialApp(home: UpdatePage()));
    await tester.pumpAndSettle();
    await tester.tapUpdate('Check for updates');
    // Flutter resets lifecycleState to null between tests. Checking metadata
    // stays in FossDrop, so only a real Settings/installer return emits resumed.
    await tester.waitForUpdate(
      () => ready('Download and install'),
      'checking for updates',
    );

    // Declining unknown-source access removes the downloaded APK and resets UI.
    await visitSettings('updater-settings-denied', 'Download and install');
    expect(await apk.exists(), isFalse);
    expect(apk.parent.listSync(), isEmpty);
    expect(find.text('Open installer'), findsNothing);
    expect(downloads, 1);

    // Granting it must retain the verified APK for the existing next step.
    await visitSettings('updater-settings-granted', 'Open installer');
    expect(await apk.length(), size);
    expect((await sha256.bind(apk.openRead()).first).toString(), sha);
    expect(downloads, 2);

    await cancelInstaller('full', 'Open installer', 0);
    debugPrint(
      'Android updater: denied/granted source permission, retained APK, '
      'protected installer URI and installer cancellation cleanup passed',
    );

    // A second manual check advertises a private delta to the same newer,
    // matching-key APK. This time only the patch may be downloaded.
    await android('updater-installer-patch');
    final patchSize = await patch.length();
    expect(patchSize, lessThan(size));
    offerPatch = true;
    await tester.tapUpdate('Check for updates');
    await tester.waitForUpdate(
      () =>
          ready('Download and install') &&
          find.textContaining('Selected: patch;').evaluate().isNotEmpty,
      'selecting the matching-key installer patch',
    );
    expect(patchDownloads, 0);
    await cancelInstaller('patch', 'Download and install', 1);
    debugPrint(
      'Android updater: matching-key patch $patchSize → $size bytes; verified '
      'installer handoff, no full download, protected URI and Cancel cleanup',
    );

    // Retry that exact offer. After a bad patch the complete matching-key APK
    // must still reach Android's installer, with no extra release lookup.
    final patchUrl = requests.singleWhere((u) => u.path.endsWith('.fdpatch'));
    requests.clear();
    damagePatch = true;
    await cancelInstaller(
      'fallback',
      'Download and install',
      2,
      expectedDownloads: 3,
    );
    expect(requests, [patchUrl, patchUrl.resolve(name)]);
    debugPrint(
      'Android updater: damaged matching-key patch fell back to one verified '
      '$size-byte APK; protected installer URI and Cancel cleanup passed',
    );
  } finally {
    HttpOverrides.global = previous;
    for (final file in [fixture, patchedMetadata, patch]) {
      if (await file.exists()) await file.delete();
    }
  }
}

Future<void> verifyAndroidDeltas(
  WidgetTester tester,
  Future<void> Function(String) android,
) async {
  final installed = (await _channel.invokeMapMethod<String, Object>('info'))!;
  final source = File(installed['sourcePath'] as String);
  final cache = (await _updateFile(_installerSha)).parent;
  final prefix = '${cache.parent.path}/delta-fixture';
  final metadata = File('$prefix.json');
  final patch = File('$prefix.fdpatch');
  final target = File('$prefix.apk');
  await android('updater-delta');
  final updates = AndroidUpdates();
  final requests = <String>[];
  var checks = 0;
  var corrupt = false;
  Stream<List<int>> Function() completeApk = () => target.openRead();

  Stream<List<int>> pausedApk(Completer<void> gate) async* {
    // Let the first block reach disk. Hold the rest until the user cancels.
    const block = 64 * 1024;
    yield* target.openRead(0, block);
    await gate.future;
    yield* target.openRead(block);
  }

  final previous = HttpOverrides.current;
  HttpOverrides.global = UpdateNetwork((uri) {
    if (uri == _latest) {
      checks++;
      return UpdateResponse(metadata.openRead(), metadata.lengthSync());
    }
    final name = uri.pathSegments.last;
    requests.add(name);
    if (name.endsWith('.fdpatch')) {
      final bytes = corrupt ? _damagedPatch(patch) : patch.openRead();
      return UpdateResponse(bytes, patch.lengthSync());
    }
    if (name == 'fossdrop-android-$_version-x86_64.apk') {
      return UpdateResponse(completeApk(), target.lengthSync());
    }
    throw StateError('Unexpected Android update asset: $uri');
  });
  try {
    final release = (await updates.check())!;
    expect(release.version, _version);
    expect(
      release.splits.keys,
      unorderedEquals(['arm64-v8a', 'armeabi-v7a', 'x86_64']),
    );
    expect(release.abi, 'x86_64');
    expect(release.size, await target.length());
    expect(release.full.size, greaterThan(release.size));
    final delta = release.patch!;
    expect(delta.size, lessThan(release.size));
    expect(delta.size, await patch.length());
    final apk = await _updateFile(release.sha);
    final signedHash = (await sha256.bind(target.openRead()).first).toString();
    expect(release.sha, signedHash);
    Future<void> verifiedOutput() async {
      expect(await updates.exists(release), isTrue);
      expect(await FileSystemEntity.identical(source.path, apk.path), isFalse);
      expect((await sha256.bind(apk.openRead()).first).toString(), signedHash);
      expect(cache.listSync().map((f) => f.path), [apk.path]);
    }

    await updates.download(release, (_) {});
    expect(requests, [delta.name]);
    await verifiedOutput();
    debugPrint(
      'Android delta: installed APK → signed x86_64 SHA-256 matched; '
      'patch ${delta.size}, ABI ${release.size}, universal ${release.full.size} bytes',
    );

    // The signed release is genuine but the installed test app uses the runner
    // debug key. Even a byte-perfect reconstruction must be rejected here.
    await expectLater(
      updates.install(release),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'identity',
        ),
      ),
    );
    expect(cache.listSync(), isEmpty);
    debugPrint(
      'Android delta: native checks rejected the different signing key',
    );

    requests.clear();
    corrupt = true;
    await updates.download(release, (_) {});
    expect(requests, [delta.name, release.apk.name]);
    await verifiedOutput();
    debugPrint(
      'Android delta: corrupt patch fell back to the exact complete x86_64 APK',
    );

    requests.clear();
    corrupt = false;
    final token = UpdateCancellation();
    await expectLater(
      updates.download(release, (_) => token.cancel(), cancellation: token),
      throwsA(isA<UpdateCancelled>()),
    );
    expect(requests, [delta.name]);
    expect(cache.listSync(), isEmpty);
    expect(
      (await sha256.bind(source.openRead()).first).toString(),
      release.sourceSha,
    );
    debugPrint(
      'Android delta: cancellation cleared staging without fallback; installed APK unchanged',
    );

    requests.clear();
    corrupt = true;
    final gate = Completer<void>();
    completeApk = () => pausedApk(gate);
    try {
      await tester.pumpWidget(const MaterialApp(home: UpdatePage()));
      await tester.pumpAndSettle();
      expect(checks, 1, reason: 'Opening App updates must not contact GitHub');
      await tester.tapUpdate('Check for updates');
      await tester.waitForUpdate(
        () => find.text('Download and install').evaluate().isNotEmpty,
        'displaying installed-base patch sizes',
      );
      expect(checks, 2);
      expect(requests, isEmpty, reason: 'Checking must not download an asset');
      final details = tester
          .widget<Text>(find.textContaining('Full universal APK:'))
          .data!;
      String size(int bytes) =>
          '${(bytes / 1048576).toStringAsFixed(2)} MiB ($bytes bytes)';
      expect(
        details,
        contains('Full universal APK: ${size(release.full.size)}'),
      );
      for (final entry in release.splits.entries) {
        expect(
          details,
          contains('${entry.key} APK: ${size(entry.value.size)}'),
        );
      }
      expect(details, contains('Patch: ${size(delta.size)}'));
      expect(
        details,
        contains(
          'Selected: patch; complete APK fallback: ${size(release.size)}',
        ),
      );
      await tester.tapUpdate('Download and install');
      await tester.waitForUpdate(
        () => cache
            .listSync(recursive: true)
            .whereType<File>()
            .any(
              (file) =>
                  file.path.endsWith('/update.part') && file.lengthSync() > 0,
            ),
        'writing the complete APK fallback',
      );
      await tester.ensureVisible(find.text('Cancel update'));
      await tester.pump();
      expect(
        find.textContaining(
          'Downloading the complete APK (${size(release.size)})',
        ),
        findsOneWidget,
      );
      await tester.tapUpdate('Cancel update');
    } finally {
      gate.complete();
    }
    await tester.waitForUpdate(
      () => find
          .text('Update cancelled. Downloaded files removed.')
          .evaluate()
          .isNotEmpty,
      'cancelling the complete APK fallback',
    );
    expect(find.text('Cancel update'), findsNothing);
    expect(find.text('Open installer'), findsNothing);
    expect(requests, [delta.name, release.apk.name]);
    expect(cache.listSync(), isEmpty);
    debugPrint(
      'Android update UI: manual check, universal/ABI/patch/fallback sizes and cancellation of a partial fallback passed',
    );

    // Retry without a new lookup. The patch is still bad. Supply every byte
    // of the advertised ABI response, corrupting only its final byte in transit.
    requests.clear();
    var delivered = 0;
    completeApk = () async* {
      await for (final block in target.openRead()) {
        delivered += block.length;
        if (delivered == release.size) block.last ^= 1;
        yield block;
      }
    };
    await tester.tapUpdate('Download and install');
    await tester.waitForUpdate(
      () => find
          .text('The APK failed its size or SHA-256 check.')
          .evaluate()
          .isNotEmpty,
      'rejecting the damaged complete APK',
    );
    expect(checks, 2);
    expect(requests, [delta.name, release.apk.name]);
    expect(delivered, release.size);
    expect(cache.listSync(), isEmpty);
    expect(await updates.exists(release), isFalse);
    expect(find.text('Open installer'), findsNothing);
    expect(find.text('Cancel update'), findsNothing);
    final retry = find.widgetWithText(FilledButton, 'Download and install');
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
    expect(
      (await sha256.bind(source.openRead()).first).toString(),
      release.sourceSha,
    );
    debugPrint(
      'Android update UI: rejected bad patch and same-size $delivered-byte damaged fallback; cache empty, installed APK unchanged and retry enabled',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  } finally {
    HttpOverrides.global = previous;
    for (final file in [metadata, patch, target]) {
      if (await file.exists()) await file.delete();
    }
  }
}
