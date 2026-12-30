// SPDX-License-Identifier: Apache-2.0
// AOSP-only helper. Network responses are local fixtures, but UpdatePage,
// native APK identity checks, Settings and the package installer are real.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fossdrop/update_page.dart';

Future<void> verifyAndroidInstaller(
  WidgetTester tester,
  Future<void> Function(String) android,
) async {
  const channel = MethodChannel('org.fossdrop/updates');
  const version = int.fromEnvironment('FOSSDROP_INSTALLER_VERSION');
  const size = int.fromEnvironment('FOSSDROP_INSTALLER_SIZE');
  const sha = String.fromEnvironment('FOSSDROP_INSTALLER_SHA');
  final installed = (await channel.invokeMapMethod<String, Object>('info'))!;
  expect(version, greaterThan(installed['version'] as int));
  final args = {'version': version, 'sha': sha};
  final apk = File((await channel.invokeMethod<String>('path', args))!);
  // This copy is outside cache/updates so cleanup cannot remove the fixture.
  final fixture = File('${apk.parent.parent.path}/installer-fixture.apk');
  await android('updater-fixture');
  expect(await fixture.length(), size);
  expect((await sha256.bind(fixture.openRead()).first).toString(), sha);
  debugPrint('Android updater: verified $size-byte test fixture for $version');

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
  var downloads = 0;

  Future<void> until(
    bool Function() condition,
    String stage, {
    bool pump = true,
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > const Duration(seconds: 45)) {
        fail(
          'Timeout at updater stage $stage; lifecycle: '
          '${tester.binding.lifecycleState}; '
          '${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
        );
      }
      if (pump && tester.binding.framesEnabled) {
        await tester.pump(const Duration(milliseconds: 100));
      } else {
        // A paused Android Activity does not render Flutter frames.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  bool ready(String label) {
    final buttons = find.widgetWithText(FilledButton, label).evaluate();
    return buttons.length == 1 &&
        (buttons.single.widget as FilledButton).onPressed != null;
  }

  Future<void> tap(String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target.hitTestable());
  }

  // A timed pump queued while resumed can deadlock if Android takes focus
  // before the frame is drawn. The installer dialog can leave us inactive
  // rather than fully paused; the host checks the actual system UI in both cases.
  Future<void> leaving({bool dialog = false}) => until(
    () =>
        tester.binding.lifecycleState == AppLifecycleState.paused ||
        (dialog && tester.binding.lifecycleState == AppLifecycleState.inactive),
    'leaving for Android ${dialog ? 'installer' : 'Settings'}',
    pump: false,
  );
  Future<void> returned(String button) async {
    await until(
      () => tester.binding.lifecycleState == AppLifecycleState.resumed,
      'resuming FossDrop',
      pump: false,
    );
    // Don't match the stale button from the last frame before leaving the app.
    await tester.pump();
    await until(() => ready(button), 'returning to $button');
  }

  Future<void> visitSettings(String stage, String button) async {
    await tap('Download and install');
    // Start the driver during the download, while FossDrop can still open the
    // control socket. It waits for the real Settings switch before responding.
    await Future.wait([android(stage), leaving()]);
    await returned(button);
  }

  final previous = HttpOverrides.current;
  // Keep Flutter's binding and widgets in the same zone. Only this final test
  // section uses fixture HTTP, and no native channel or installer is mocked.
  HttpOverrides.global = _Network((requested) {
    if (requested ==
        Uri.https(
          'api.github.com',
          '/repos/Skyspeedy/Fossdrop/releases/latest',
        )) {
      return _Response(Stream.value(metadata), metadata.length);
    }
    if (requested == url) {
      downloads++;
      debugPrint('Android updater: starting fixture download $downloads');
      return _Response(fixture.openRead(), size);
    }
    throw StateError('Unexpected updater test request: $requested');
  });
  try {
    await tester.pumpWidget(const MaterialApp(home: UpdatePage()));
    await tester.pumpAndSettle();
    await tap('Check for updates');
    // Flutter resets lifecycleState to null between tests. Checking metadata
    // stays in FossDrop, so only a real Settings/installer return emits resumed.
    await until(() => ready('Download and install'), 'checking for updates');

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

    await tap('Open installer');
    await Future.wait([
      android('updater-installer-open'),
      leaving(dialog: true),
    ]);
    // Never remove the FileProvider backing file while Android is reading it.
    expect(await channel.invokeMethod<bool>('cleanup'), isFalse);
    expect(await apk.exists(), isTrue);
    expect(downloads, 2, reason: 'Open installer must reuse the verified APK');
    await android('updater-installer-cancel');
    await returned('Download and install');
    expect(await apk.exists(), isFalse);
    expect(apk.parent.listSync(), isEmpty);
    expect(find.text('Open installer'), findsNothing);
    expect(
      find.text('Installer closed. The downloaded APK has been removed.'),
      findsOneWidget,
    );
    final after = (await channel.invokeMapMethod<String, Object>('info'))!;
    expect(
      after['version'],
      installed['version'],
      reason: 'Installer was cancelled, not confirmed',
    );
    debugPrint(
      'Android updater: denied/granted source permission, retained APK, '
      'protected installer URI and installer cancellation cleanup passed',
    );
  } finally {
    HttpOverrides.global = previous;
    if (await fixture.exists()) await fixture.delete();
  }
}

class _Network extends HttpOverrides {
  _Network(this.response);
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
  _Response(this.stream, this.contentLength);
  final Stream<List<int>> stream;
  @override
  final int contentLength;
  @override
  int get statusCode => HttpStatus.ok;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
