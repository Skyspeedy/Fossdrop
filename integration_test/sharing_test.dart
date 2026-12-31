// SPDX-License-Identifier: Apache-2.0
// Run in a fresh CI user profile / disposable emulator. The peer uses its own
// native engine and certificate, with no dependence on multicast in the VM.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fossdrop/appearance.dart';
import 'package:fossdrop/discovery.dart';
import 'package:fossdrop/engine.dart';
import 'package:fossdrop/file_browser.dart';
import 'package:fossdrop/files.dart';
import 'package:fossdrop/main.dart';
import 'package:fossdrop/optical.dart';
import 'package:fossdrop/optical_view.dart';
import 'package:fossdrop/session.dart';

import 'android_updates.dart';
import 'optical_display.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const emulator = bool.fromEnvironment('FOSSDROP_ADB_TEST');
  Future<void> android(String stage) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, 48131);
    try {
      socket.writeln(stage);
      await socket.flush();
      final response = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 75));
      expect(response, 'ok', reason: stage);
    } finally {
      socket.destroy();
    }
  }

  testWidgets('pair, accept, restart, send back and clear on the native host', (
    tester,
  ) async {
    final temp = await Directory.systemTemp.createTemp('fossdrop-peer-');
    addTearDown(() => temp.delete(recursive: true));
    if (Platform.isAndroid) {
      const updates = MethodChannel('org.fossdrop/updates');
      final info = (await updates.invokeMapMethod<String, Object>('info'))!;
      expect(info['abis'], isNotEmpty);
      expect(await File(info['sourcePath'] as String).exists(), isTrue);
      final bytes = utf8.encode('not an APK');
      final args = {
        'version': (info['version'] as int) + 1,
        'sha': sha256.convert(bytes).toString(),
      };
      final apk = File((await updates.invokeMethod<String>('path', args))!);
      await apk.parent.create(recursive: true);
      await apk.writeAsBytes(bytes);
      final partial = File(
        p.join(apk.parent.path, 'download-stale', 'update.part'),
      );
      await partial.parent.create();
      await partial.writeAsBytes(bytes);
      expect(await updates.invokeMethod<bool>('cleanup'), isTrue);
      expect(apk.parent.listSync(), isEmpty);
      await apk.writeAsBytes(bytes);
      expect(await updates.invokeMethod<bool>('exists', args), isTrue);
      await expectLater(
        updates.invokeMethod<bool>('install', args),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'identity'),
        ),
      );
      expect(await updates.invokeMethod<bool>('exists', args), isFalse);
      debugPrint(
        'Android updater: native cleanup and invalid APK rejection passed',
      );
    }
    final peer = Engine(temp.path, 'Test phone', '');
    addTearDown(peer.close);
    final info = peer.call(['info']);
    final route = Endpoint(
      info[0],
      'Test phone',
      '127.0.0.1',
      int.parse(info[1]),
    );
    // Use the production application shell so navigation, preference loading
    // and the lifetime of both sessions match a normal launch.
    Future<Session> openApp() async {
      final appearance = await AppAppearance.load();
      await tester.pumpWidget(App(name: 'FossDrop', appearance: appearance));
      final clock = Stopwatch()..start();
      while (find.byType(Home).evaluate().isEmpty) {
        if (clock.elapsed > const Duration(seconds: 20) ||
            find.text('Try again').evaluate().isNotEmpty) {
          fail('FossDrop did not open the native session');
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      return tester.widget<Home>(find.byType(Home)).model;
    }

    var session = await openApp();
    expect(session.inbox, isEmpty, reason: 'Use a fresh test profile');
    expect(session.peers, isEmpty, reason: 'Use a fresh test profile');
    expect(session.autoAcceptText, isTrue);
    final identity = session.pin;

    // A paused Activity doesn't render frames. Let timers/FFI run without pump.
    var offscreen = false;
    Future<void> until(bool Function() condition, String stage) async {
      final clock = Stopwatch()..start();
      while (!condition()) {
        if (clock.elapsed > const Duration(seconds: 20)) {
          fail('Timeout at $stage: ${session.message}');
        }
        if (offscreen) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        } else {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      if (!offscreen) await tester.pump();
    }

    Future<List<String>> event(String kind) async {
      List<String> fields = [];
      await until(() {
        fields = peer.call(['poll']);
        if (fields.isEmpty) return false;
        if (fields.first == 'failed' && kind != 'failed') {
          fail('Peer: ${fields[2]}');
        }
        return fields.first == kind;
      }, kind);
      return fields;
    }

    Future<void> tapVisible(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target.hitTestable());
    }

    await until(() => !session.discovery.refreshing, 'start discovery');
    ColorScheme colors(Finder target) =>
        Theme.of(tester.element(target)).colorScheme;
    Future<void> choose(String label) async {
      final chip = find.ancestor(
        of: find.text(label),
        matching: find.byType(ChoiceChip),
      );
      // ChoiceChip redirects hits inside the control. The label itself can
      // be outside the hit-test path even when the chip is fully visible.
      expect(tester.widget<ChoiceChip>(chip).onSelected, isNotNull);
      await tapVisible(chip);
      await until(
        () => tester.widget<ChoiceChip>(chip).selected,
        'save $label',
      );
      await tester.pumpAndSettle();
    }

    await tapVisible(find.byTooltip('Appearance'));
    await tester.pumpAndSettle();
    final settings = find.byType(AppearancePage);
    await choose('Light');
    expect(colors(settings).brightness, Brightness.light);
    final teal = colors(settings).primary;
    await choose('Ocean');
    final lightOcean = colors(settings);
    expect(lightOcean.primary, isNot(teal));
    await choose('Dark');
    final ocean = colors(settings);
    expect(ocean.brightness, Brightness.dark);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(colors(find.byType(Home)), ocean);
    expect(session.background.enabled, isFalse);
    await tester.tap(find.text('Background receiving'));
    await until(() => !session.background.busy, 'enable background receiving');
    expect(session.background.enabled, isTrue, reason: session.message);
    final pairDevice = find.text('Pair device');
    await tester.dragUntilVisible(
      pairDevice.hitTestable(),
      find.byType(ListView),
      const Offset(0, -160),
    );
    await tapVisible(pairDevice);
    await tester.pumpAndSettle();
    await tapVisible(find.text('Show QR and code'));
    await tester.pumpAndSettle();
    peer.call([
      'pair',
      identity,
      '127.0.0.1',
      '${session.discovery.port}',
      session.code!,
    ]);
    final confirmation = await event('confirm');
    await until(() => session.requests.isNotEmpty, 'compare');
    expect(session.requests.values.single.detail, confirmation[4]);
    peer.call(['reply', confirmation[1], 'yes']);
    await tester.tap(find.text('Confirm'));
    await event('paired');
    await until(() => session.peers.containsKey(route.pin), 'trust');
    expect(session.peers[route.pin]!.auto, isFalse);

    final source = File(p.join(temp.path, 'sample.bin'));
    final bytes = List<int>.generate(300007, (i) => i % 251);
    await source.writeAsBytes(bytes);
    peer.call([
      'send',
      identity,
      '127.0.0.1',
      '${session.discovery.port}',
      source.path,
      'sample.bin',
    ]);
    await until(() => session.requests.isNotEmpty, 'offer');
    expect(session.inbox, isEmpty);
    expect(colors(find.byType(RequestPopup)), ocean);
    await tester.tap(find.text('Accept'));
    await event('sent');
    await until(() => session.inbox.isNotEmpty, 'receive');
    final receivedPath = session.inbox.single.source.path;
    expect(await File(receivedPath).readAsBytes(), orderedEquals(bytes));
    debugPrint('Native session: paired and verified IP receipt');

    session.enableOptical(true);
    Future<OpticalFile> scan(File fixture, String name) async {
      final stream = await OpticalStream.prepare(fixture.path, name);
      final collector = OpticalCollector();
      for (var i = 0; i < stream.count; i++) {
        collector.add(stream.frame(i));
      }
      return collector.open();
    }

    final folder = Directory(p.dirname(p.dirname(receivedPath)));
    final opticalBytes = bytes.take(513).toList();
    final sample = await File(p.join(temp.path, 'qr-source'))
        .writeAsBytes(opticalBytes);
    final optical = await scan(sample, 'sample.bin');
    Future<bool> decideOptical(String action) async {
      final context = tester.element(find.byType(Home));
      final pending = session.receiveOptical(
        optical,
        confirm: () => reviewOptical(context, optical),
      );
      await until(
        () => find.text('Accept file QR?').evaluate().isNotEmpty,
        'optical consent',
      );
      await tester.pumpAndSettle();
      expect(
        await folder.list().length,
        1,
        reason: 'Publish only after consent',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(action),
        ),
      );
      await tester.pumpAndSettle();
      return pending;
    }

    expect(await decideOptical('Decline'), isFalse);
    expect(session.inbox.length, 1);
    expect(await folder.list().length, 1);
    expect(await decideOptical('Accept'), isTrue);
    final opticalPath = session.inbox.first.source.path;
    expect(session.inbox.length, 2);
    expect(p.isWithin(folder.path, opticalPath), isTrue);
    expect(opticalPath, isNot(receivedPath));
    expect(await File(opticalPath).readAsBytes(), orderedEquals(opticalBytes));
    expect(await File(receivedPath).readAsBytes(), orderedEquals(bytes));
    final unsafe = await scan(sample, '../outside.bin');
    Future<bool> noPrompt() async => fail('No receive prompt expected');
    await expectLater(
      session.receiveOptical(unsafe, confirm: noPrompt),
      throwsFormatException,
    );
    expect(await folder.list().length, 2);

    Future<void> toggleSharedText(bool enabled) async {
      final title = find.text('Auto-accept shared text');
      final list = find.byType(ListView);
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, 1000));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        title.hitTestable(),
        list,
        const Offset(0, -160),
      );
      await tapVisible(title);
      await session.settingsSaved;
      expect(session.autoAcceptText, enabled);
    }

    session.policy(session.peers[route.pin]!, true);
    await toggleSharedText(false);
    await tester.pumpWidget(const SizedBox.shrink());
    session = await openApp();
    expect(colors(find.byType(Home)), ocean);
    final restored = await AppAppearance.load();
    expect(restored.mode, ThemeMode.dark);
    expect(restored.palette, AppPalette.ocean);
    expect(session.pin, identity);
    expect(session.background.enabled, isTrue, reason: session.message);
    expect(session.peers[route.pin]?.auto, isTrue);
    expect(session.autoAcceptText, isFalse);
    expect(
      session.inbox.map((item) => item.source.path),
      unorderedEquals([receivedPath, opticalPath]),
    );
    session.enableOptical(true);
    await expectLater(
      session.receiveOptical(optical, confirm: noPrompt),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('already received'),
        ),
      ),
    );
    debugPrint(
      'Native session: verified unpaired optical consent, restart and replay rejection',
    );
    session.enableOptical(false);
    await expectLater(
      session.receiveOptical(optical, confirm: noPrompt),
      throwsStateError,
    );

    await until(() => !session.discovery.refreshing, 'restart discovery');
    session.route(route);
    session.select(Source.local(receivedPath));
    await tester.pumpAndSettle();
    final send = find.descendant(
      of: find.byType(ListTile),
      matching: find.text('Send'),
    );
    await tapVisible(send);
    final offer = await event('offer');
    expect(offer[3], 'sample.bin');
    peer.call(['reply', offer[1], 'yes']);
    final received = await event('received');
    expect(await File(received[3]).readAsBytes(), orderedEquals(bytes));
    await until(() => session.transfers.isEmpty, 'verify');
    await tester.pumpAndSettle();
    await tapVisible(find.text('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Clear'),
      ),
    );
    await until(() => session.inbox.isEmpty, 'clear');
    expect(await File(receivedPath).exists(), isFalse);
    expect(await File(opticalPath).exists(), isFalse);
    expect(await source.exists(), isTrue);
    const note = '  Café 🍵\nhttps://example.org/  ';
    // This peer can send ordinary files automatically. The independent text
    // opt-out must still require a decision after restoring the session.
    final incoming = await File(p.join(temp.path, 'note.txt'))
        .writeAsString(note);
    void offerText() {
      peer.call([
        'send',
        identity,
        '127.0.0.1',
        '${session.discovery.port}',
        incoming.path,
        'Shared text.txt',
      ]);
    }

    offerText();
    await until(() => session.requests.isNotEmpty, 'restored text opt-out');
    expect(find.text('Text from Test phone'), findsOneWidget);
    expect(find.text('Shared text.txt'), findsOneWidget);
    expect(colors(find.byType(RequestPopup)), ocean);
    debugPrint(
      'Native appearance: Light, Ocean and Dark selected; Dark Ocean restored on Home and verified on file and text prompts',
    );
    expect(session.inbox, isEmpty);
    await tester.tap(find.text('Decline'));
    expect((await event('failed'))[2], contains('declined'));
    expect(session.requests, isEmpty);
    expect(session.inbox, isEmpty);
    expect(await folder.list().isEmpty, isTrue);

    await toggleSharedText(true);
    offerText();
    await event('sent');
    await until(() => session.inbox.isNotEmpty, 'automatic shared text');
    expect(session.requests, isEmpty);
    final autoText = session.inbox.single.source;
    expect(autoText.name, 'Shared text.txt');
    expect(
      await File(autoText.path).readAsBytes(),
      orderedEquals(utf8.encode(note)),
    );
    await session.clearRecent();
    expect(await File(autoText.path).exists(), isFalse);
    debugPrint(
      'Native session: restored text opt-out over file auto-accept, declined with empty inbox, re-enabled and verified UTF-8 bytes',
    );

    // On small screens Clear scrolls the header out of the lazy list.
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 1000));
    await tester.pumpAndSettle();
    await tapVisible(find.text('Send'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), note);
    await tester.tap(find.text('Choose device'));
    await until(() => session.sharing != null, 'stage text');
    await tester.pumpAndSettle();
    final draft = session.sharing!;
    expect(session.transfers, isEmpty);
    await tapVisible(send);
    // The paired peer uses the default text policy. No approval is needed.
    final textReceipt = await event('received');
    expect(textReceipt[2], 'Shared text.txt');
    expect(
      await File(textReceipt[3]).readAsBytes(),
      orderedEquals(utf8.encode(note)),
    );
    await until(
      () => session.transfers.isEmpty && !File(draft.path).existsSync(),
      'finish text',
    );

    // The native engine has eight job slots. A larger batch must still send
    // every file and let an ask-first recipient handle one offer at a time.
    final batch = <Source>[];
    for (var index = 0; index < 10; index++) {
      final file = await File(p.join(temp.path, 'batch-$index.bin'))
          .writeAsBytes([index]);
      batch.add(Source.local(file.path));
    }
    session.selectMany(batch);
    session.sendMany(route.pin);
    expect(session.sharingBatch, isEmpty);
    expect(session.pendingBatchCount, 9);
    for (var index = 0; index < batch.length; index++) {
      final next = await event('offer');
      expect(next[3], batch[index].name);
      expect(session.transfers.length, 1);
      peer.call(['reply', next[1], 'yes']);
      final receipt = await event('received');
      expect(await File(receipt[3]).readAsBytes(), orderedEquals([index]));
    }
    await until(
      () => session.transfers.isEmpty && session.pendingBatchCount == 0,
      'finish batch',
    );

    // Hold the first offer open so the queue cannot race the user's choice.
    // Dropping the rest must leave that offer live, even if it is declined.
    final pending = [
      Source(source.path, 'pending-0.bin'),
      Source(batch[0].path, 'pending-1.bin'),
      Source(batch[1].path, 'pending-2.bin'),
    ];
    final peerInbox = Directory(p.join(temp.path, 'Inbox'));
    Set<String> pendingReceipts() => peerInbox
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => p.basename(file.path).startsWith('pending-'))
        .map((file) => file.path)
        .toSet();
    final homeList = find.byType(ListView);
    session.selectMany(pending);
    await tester.pumpAndSettle();
    await tester.drag(homeList, const Offset(0, 1000));
    await tester.pumpAndSettle();
    await tapVisible(find.text('Send 3'));
    final held = await event('offer');
    expect(held[3], pending.first.name);
    expect(session.pendingBatchCount, 2);
    final firstTransfer = session.transfers.values.single;
    // The indeterminate progress bar keeps animating until the peer replies.
    final cancelRest = find.text('Cancel remaining').hitTestable();
    await tester.dragUntilVisible(cancelRest, homeList, const Offset(0, -160));
    await tester.tap(cancelRest);
    await tester.pump();
    expect(session.pendingBatchCount, 0);
    expect(session.transfers.values.single, same(firstTransfer));
    expect(firstTransfer.active, isTrue);
    expect(find.text('Cancel remaining'), findsNothing);
    peer.call(['reply', held[1], 'no']);
    final declined = await event('failed');
    expect(declined[1], held[1]);
    expect(declined[2], 'Declined');
    await until(() => firstTransfer.failed, 'declined batch item');
    expect(firstTransfer.status, contains('declined'));
    expect(session.transfers.values.single, same(firstTransfer));
    await tester.pumpAndSettle();
    await tapVisible(find.text('Resume'));
    await tester.pumpAndSettle();
    expect(session.sharing, same(pending.first));
    expect(session.sharingBatch, isEmpty);
    expect(session.transfers, isEmpty);
    expect(peer.call(['poll']), isEmpty);
    expect(pendingReceipts(), isEmpty);
    await tester.drag(homeList, const Offset(0, 1000));
    await tester.pumpAndSettle();
    await tapVisible(send);
    final retry = await event('offer');
    expect(retry[1], isNot(held[1]));
    expect(retry[3], pending.first.name);
    peer.call(['reply', retry[1], 'yes']);
    final retried = await event('received');
    expect(retried[1], retry[1]);
    expect(retried[2], pending.first.name);
    await until(() => session.transfers.isEmpty, 'retry first item only');
    expect(pendingReceipts(), {retried[3]});
    expect(await File(retried[3]).readAsBytes(), orderedEquals(bytes));
    expect(await File(pending[1].path).readAsBytes(), [0]);
    expect(await File(pending[2].path).readAsBytes(), [1]);
    expect(peer.call(['poll']), isEmpty);
    debugPrint(
      'Native batch: Cancel remaining kept the first offer live; Resume waited for a device, only the retried ${bytes.length} bytes arrived',
    );

    final png = image.encodePng(image.Image(width: 3, height: 2));
    final photo = await File(p.join(temp.path, 'photo.png')).writeAsBytes(png);
    peer.call([
      'send',
      identity,
      '127.0.0.1',
      '${session.discovery.port}',
      photo.path,
      'photo.png',
    ]);
    await event('sent');
    await until(() => session.inbox.isNotEmpty, 'automatic image');
    final item = session.inbox.single.source;
    expect(item.kind, ContentKind.image);
    expect(await File(item.path).readAsBytes(), orderedEquals(png));
    expect(find.byType(AlertDialog), findsNothing);
    await session.clearRecent();
    expect(await File(item.path).exists(), isFalse);
    debugPrint(
      'Native session: verified return transfer, clear, text and image',
    );

    if (emulator) {
      await android('share');
      await until(() => session.sharing != null, 'Android shared text');
      final cancelled = session.sharing!;
      expect(await cancelled.readText(), 'android-shared-text');
      expect(session.transfers, isEmpty);
      await tapVisible(find.byTooltip('Remove selection'));
      await until(
        () =>
            session.sharing == null &&
            !File(cancelled.path).parent.existsSync(),
        'discard Android shared text',
      );
      expect(session.transfers, isEmpty);
      expect(peer.call(['poll']), isEmpty);

      await android('share-text-again');
      await until(() => session.sharing != null, 'second Android shared text');
      final shared = session.sharing!;
      const body = 'android-shared-text-Café';
      expect(shared.name, 'Shared text.txt');
      expect(await shared.readText(), body);
      expect(shared.path, isNot(cancelled.path));
      expect(session.transfers, isEmpty);
      expect(peer.call(['poll']), isEmpty);
      await tapVisible(send);
      final receipt = await event('received');
      expect(receipt[2], shared.name);
      expect(
        await File(receipt[3]).readAsBytes(),
        orderedEquals(utf8.encode(body)),
      );
      await until(
        () =>
            session.transfers.isEmpty && !File(shared.path).parent.existsSync(),
        'finish Android shared text',
      );
      expect(session.sharing, isNull);
      debugPrint(
        'Android verified ACTION_SEND text cancellation, manual peer choice, exact UTF-8 receipt and both draft removals',
      );
      const fixtureName = 'selection.txt';
      const fixtureText = 'FossDrop picker fixture\n';
      Future<void> browseFiles({
        bool shortcut = false,
        bool images = false,
      }) async {
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, 1000));
        await tester.pumpAndSettle();
        if (shortcut) {
          await tapVisible(find.text('Files'));
        } else {
          await tapVisible(find.text('Send'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(images ? 'Image' : 'File'));
        }
        await tester.pumpAndSettle();
        await until(
          () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
          'load file browser',
        );
        expect(colors(find.byType(FileBrowser)), ocean);
      }

      Future<void> checkSortOrders({bool reopened = false}) async {
        await tapVisible(find.text('SortFixtures'));
        const a = 'alpha.txt', m = 'middle.txt', z = 'zulu.txt';
        await until(
          () => find.text(a).evaluate().isNotEmpty,
          'load sort fixtures',
        );

        void expectOrder(List<String> names) {
          final rows = [
            'Subfolder',
            ...names,
          ].map((name) => tester.getTopLeft(find.text(name)).dy).toList();
          for (var i = 1; i < rows.length; i++) {
            expect(rows[i - 1], lessThan(rows[i]), reason: names.join(', '));
          }
        }

        expectOrder(reopened ? [a, z, m] : [a, m, z]);
        for (final (label, names) in [
          ('Name: Z–A', [z, m, a]),
          ('Newest first', [m, a, z]),
          ('Oldest first', [z, a, m]),
          ('Smallest first', [m, z, a]),
          ('Name: A–Z', [a, m, z]),
          // Leave a non-default choice for the AOSP process-restart check.
          ('Largest first', [a, z, m]),
        ]) {
          await tapVisible(find.byTooltip('Sort by'));
          await tester.pumpAndSettle();
          await tapVisible(find.text(label));
          await tester.pumpAndSettle();
          expectOrder(names);
        }
        await tester.pageBack();
        await until(
          () => find.text(fixtureName).evaluate().isNotEmpty,
          'return from sort fixtures',
        );
        debugPrint(
          'Android verified file sort menu: name, last modified and size${reopened ? ' (restored after reopening)' : ''}',
        );
      }

      await browseFiles(images: true);
      await tapVisible(find.text('Open Android photo picker'));
      await android('photo');
      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
        'cancel Android photo picker',
      );
      expect(session.sharing, isNull);
      await tester.pageBack();
      await browseFiles();
      await tapVisible(find.text('Browse all files with Android'));
      await android('pick');
      await until(
        () => session.sharing != null,
        'picker selection after recreation',
      );
      expect(session.sharing!.name, fixtureName);
      expect(await session.sharing!.readText(), fixtureText);
      final staged = File(session.sharing!.path).parent;
      session.select(null);

      Set<String> stagedPaths() => staged.listSync().map((f) => f.path).toSet();
      const pngHash =
          '97a3a410c9bca540512251c37ce63982edccbed54c6f2e1d06ec717b9f753e29';
      Future<void> previewPng({required bool temporary}) async {
        final before = stagedPaths();
        final row = find.text('thumbnail.png');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.longPress(row.hitTestable());
        final dialog = find.byType(AlertDialog);
        final picture = find.descendant(
          of: dialog,
          matching: find.byType(RawImage),
        );
        await until(() => picture.evaluate().isNotEmpty, 'PNG preview');
        final decoded = tester.widget<RawImage>(picture).image!;
        expect((decoded.width, decoded.height), (2, 2));
        expect(decoded.debugDisposed, isFalse);
        if (temporary) {
          final copy = File(stagedPaths().difference(before).single);
          expect(sha256.convert(await copy.readAsBytes()).toString(), pngHash);
        } else {
          expect(stagedPaths(), before);
        }
        // Wait for the dialog transition without settling the busy indicator.
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Close').hitTestable());
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(decoded.debugDisposed, isTrue);
        expect(stagedPaths(), before);
        expect(session.sharing, isNull);
      }

      await browseFiles(shortcut: true);
      await tapVisible(find.text('Add location'));
      await android('folder');
      final folder = find.text('000FossDropFixture');
      await until(() => folder.evaluate().isNotEmpty, 'retained folder grant');
      await tapVisible(folder);
      await until(
        () => find.text(fixtureName).evaluate().isNotEmpty,
        'list granted folder',
      );
      await checkSortOrders();
      await previewPng(temporary: true);
      Future<void> fileMenu(String name) => tapVisible(
        find.descendant(
          of: find.ancestor(
            of: find.text(name),
            matching: find.byType(ListTile),
          ),
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await fileMenu(fixtureName);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add favorite'));
      await tester.pumpAndSettle();
      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
        'save favorite',
      );
      await tapVisible(find.text(fixtureName));
      await until(() => session.sharing != null, 'select from granted folder');
      expect(await session.sharing!.readText(), fixtureText);
      session.select(null);

      await browseFiles();
      await tapVisible(find.text('Recent'));
      await until(
        () => find.text(fixtureName).evaluate().isNotEmpty,
        'recent pick',
      );
      await tapVisible(find.text(fixtureName));
      await until(() => session.sharing != null, 'select document from Recent');
      expect(await session.sharing!.readText(), fixtureText);
      session.select(null);
      await tester.pumpAndSettle();

      await android('share-image');
      await until(() => session.sharing != null, 'Android shared image');
      final attachment = session.sharing!;
      expect(attachment.kind, ContentKind.image);
      expect(attachment.name, 'thumbnail.png');
      final original = await File(attachment.path).readAsBytes();
      expect(sha256.convert(original).toString(), pngHash);
      expect(session.transfers, isEmpty);
      await tapVisible(send);
      final imageOffer = await event('offer');
      expect(imageOffer[3], attachment.name);
      peer.call(['reply', imageOffer[1], 'yes']);
      final imageReceipt = await event('received');
      expect(
        await File(imageReceipt[3]).readAsBytes(),
        orderedEquals(original),
      );
      await until(() => session.transfers.isEmpty, 'finish shared image');
      expect(session.sharing, isNull);
      debugPrint(
        'Android verified ACTION_SEND image over caption, manual peer choice and exact received bytes',
      );

      await browseFiles();
      await until(() => folder.evaluate().isNotEmpty, 'return to locations');
      expect(folder, findsOneWidget);
      await tapVisible(folder);
      await until(
        () => find.text(fixtureName).evaluate().isNotEmpty,
        'reopen folder',
      );
      await tapVisible(find.byTooltip('Show favorites'));
      await tester.pumpAndSettle();
      expect(find.text(fixtureName), findsOneWidget);
      await tapVisible(find.byTooltip('Show recent files'));
      await tester.pumpAndSettle();
      expect(find.text('Recently picked in this folder'), findsOneWidget);
      expect(find.text(fixtureName), findsOneWidget);

      // Check both document-provider IDs and direct paths. Only edit a copy.
      Future<void> exerciseEdits(String tree, String? parent) async {
        Future<Map<String, String>> list(String? directory) async {
          final data = await platform.invokeMapMethod<Object?, Object?>(
            'folderEntries',
            {'tree': tree, 'id': directory},
          );
          expect(data!['writable'], isTrue);
          return {
            for (final row in (data['entries'] as List).cast<Map>())
              row['name'] as String: row['id'] as String,
          };
        }

        final initial = await list(parent);
        final target = initial['Target']!;
        final original = initial[fixtureName]!;
        Future<String?> edit(
          String action,
          String id,
          String name, {
          String? newName,
          bool inTarget = false,
          bool confirm = false,
        }) => platform.invokeMethod<String>('editFile', {
          'action': action,
          'tree': tree,
          'id': id,
          'name': name,
          'parent': inTarget ? target : parent,
          'destination': tree,
          'directory': target,
          'newName': newName,
          'confirmed': confirm,
        });
        final copied = (await edit('copy', original, fixtureName))!;
        await expectLater(
          edit('copy', original, fixtureName),
          throwsA(isA<PlatformException>()),
        );
        await expectLater(
          edit(
            'rename',
            copied,
            fixtureName,
            inTarget: true,
            newName: '../escape',
          ),
          throwsA(isA<PlatformException>()),
        );
        const renamed = 'edited.txt';
        final changed = (await edit(
          'rename',
          copied,
          fixtureName,
          inTarget: true,
          newName: renamed,
        ))!;
        expect((await list(target))[renamed], changed);
        final moved = await platform.invokeMethod<String>('editFile', {
          'action': 'move',
          'tree': tree,
          'id': changed,
          'name': renamed,
          'parent': target,
          'destination': tree,
          'directory': parent,
        });
        expect(await list(target), isEmpty);
        final picked = await platform.invokeMapMethod<Object?, Object?>(
          'folderPick',
          {'tree': tree, 'id': moved},
        );
        expect(await Source.android(picked!).readText(), fixtureText);
        await expectLater(
          edit('delete', moved!, renamed),
          throwsA(isA<PlatformException>()),
        );
        expect((await list(parent))[renamed], moved);
        await edit('delete', moved, renamed, confirm: true);
        expect(await list(parent), initial);
        debugPrint(
          'Android verified copy, collision refusal, rename, move and confirmed delete',
        );
      }

      final grants = await platform.invokeListMethod<Map<Object?, Object?>>(
        'folders',
      );
      await exerciseEdits(grants!.single['uri'] as String, null);
      await tester.pageBack();
      await until(() => folder.evaluate().isNotEmpty, 'back to locations');

      // Use the picker itself to stage a batch, including a selection hidden
      // by the current search. Both ordinary .txt files still require offers.
      await tapVisible(folder);
      await until(
        () => find.text('SortFixtures').evaluate().isNotEmpty,
        'reopen granted tree',
      );
      await tapVisible(find.text('SortFixtures'));
      await until(
        () => find.text('alpha.txt').evaluate().isNotEmpty,
        'open batch folder',
      );
      await fileMenu('alpha.txt');
      await tester.pumpAndSettle();
      await tapVisible(find.text('Details'));
      await tester.pumpAndSettle();
      expect(find.text('Size: 10 B'), findsOneWidget);
      expect(
        find.text('Location: 000FossDropFixture / SortFixtures'),
        findsOneWidget,
      );
      await tapVisible(find.text('Close'));
      await tester.pumpAndSettle();

      final beforePreview = stagedPaths();
      await tester.longPress(find.text('alpha.txt').hitTestable());
      await until(
        () => find.byType(SelectableText).evaluate().isNotEmpty,
        'granted preview',
      );
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        '10 bytes!!',
      );
      final preview = stagedPaths().difference(beforePreview).single;
      expect(await File(preview).readAsString(), '10 bytes!!');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Close').hitTestable());
      await tester.pumpAndSettle();
      expect(
        stagedPaths(),
        beforePreview,
        reason: 'Only the temporary preview should be removed',
      );

      await tapVisible(find.byTooltip('Select multiple files'));
      for (final (query, match, hidden) in [
        ('ZUL', 'zulu.txt', 'alpha.txt'),
        ('PhA', 'alpha.txt', 'zulu.txt'),
      ]) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.text(hidden), findsNothing);
        expect(find.text('middle.txt'), findsNothing);
        await tapVisible(find.text(match));
        await tester.pumpAndSettle();
      }
      await tapVisible(find.text('Share 2 selected'));
      await until(
        () => session.sharingBatch.length == 2,
        'stage filtered batch',
      );
      expect(session.transfers, isEmpty, reason: 'Wait for a device choice');
      expect(session.sharingBatch.map((s) => s.name), [
        'alpha.txt',
        'zulu.txt',
      ]);
      await tester.pumpAndSettle();
      await tapVisible(find.text('Send 2'));
      for (final (name, content) in [
        ('alpha.txt', '10 bytes!!'),
        ('zulu.txt', 'z'),
      ]) {
        final offer = await event('offer');
        expect(offer[3], name);
        peer.call(['reply', offer[1], 'yes']);
        final receipt = await event('received');
        expect(receipt[2], name);
        expect(await File(receipt[3]).readAsBytes(), utf8.encode(content));
      }
      await until(
        () => session.transfers.isEmpty && session.pendingBatchCount == 0,
        'send filtered batch',
      );
      debugPrint(
        'Android verified document details, preview cleanup, filtered multi-select and both received files',
      );
      await browseFiles(shortcut: true);
      expect(folder, findsOneWidget);
      await tapVisible(find.byTooltip('Remove folder access'));
      await until(() => folder.evaluate().isEmpty, 'remove folder grant');
      await tapVisible(find.text('Recent'));
      await until(
        () => find
            .text('Files picked in this browser will appear here.')
            .evaluate()
            .isNotEmpty,
        'removed grant absent from recents',
      );
      expect(find.text(fixtureName), findsNothing);
      await tapVisible(find.text('Browse'));
      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
        'reopen locations',
      );
      expect(await platform.invokeMethod<bool>('storageAccess'), isTrue);
      await tapVisible(find.text('Internal storage'));
      await until(() => folder.evaluate().isNotEmpty, 'browse shared storage');
      debugPrint('Android listed internal storage');
      await tapVisible(folder);
      await until(
        () => find.text(fixtureName).evaluate().isNotEmpty,
        'direct listing',
      );
      await checkSortOrders(reopened: true);
      await previewPng(temporary: false);
      debugPrint(
        'Android PNG preview: both thumbnails disposed, only the granted folder made a temporary copy and it was removed',
      );
      await exerciseEdits('shared:primary', '000FossDropFixture');
      await fileMenu(fixtureName);
      await tester.pumpAndSettle();
      await tapVisible(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete file?'), findsOneWidget);
      await tapVisible(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text(fixtureName));
      await until(
        () => find.byType(SelectableText).evaluate().isNotEmpty,
        'direct preview',
      );
      // The browser keeps a progress indicator active until preview closes.
      // Waiting for all animations here would wait on the dialog itself.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Close').hitTestable());
      await tester.pumpAndSettle();
      await until(
        () => find
            .descendant(
              of: find.ancestor(
                of: find.text('thumbnail.png'),
                matching: find.byType(ListTile),
              ),
              matching: find.byType(Image),
            )
            .evaluate()
            .isNotEmpty,
        'inline image thumbnail',
      );
      await tapVisible(find.text(fixtureName));
      await until(
        () => session.sharing != null,
        'select original after preview',
      );
      expect(await session.sharing!.readText(), fixtureText);
      debugPrint('Android original readable after direct preview');
      debugPrint('Android appearance: restored Dark Ocean on Files and Send');
      session.select(null);
      await browseFiles(shortcut: true);
      await tapVisible(find.text('Recent'));
      await until(
        () => find.text(fixtureName).evaluate().isNotEmpty,
        'direct storage recent pick',
      );
      await tapVisible(find.text(fixtureName));
      await until(
        () => session.sharing != null,
        'select shared file from Recent',
      );
      expect(await session.sharing!.readText(), fixtureText);
      session.select(null);
      await tester.pumpAndSettle();
      offscreen = true;
      await android('home');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.paused,
        'Android Home',
      );
      session.policy(session.peers[route.pin]!, false);
      peer.call([
        'send',
        identity,
        '127.0.0.1',
        '${session.discovery.port}',
        source.path,
        'prompt.bin',
      ]);
      await until(() => session.requests.isNotEmpty, 'background offer');
      await android('offer');
      expect(session.inbox, isEmpty);
      session.reply(session.requests.values.single, false);
      final rejection = await event('failed');
      expect(rejection[2], contains('declined'));
      session.policy(session.peers[route.pin]!, true);
      await session.settingsSaved;
    } else {
      session.background.didChangeAppLifecycleState(AppLifecycleState.hidden);
    }
    peer.call([
      'send',
      identity,
      '127.0.0.1',
      '${session.discovery.port}',
      source.path,
      'auto.bin',
    ]);
    await event('sent');
    await until(() => session.inbox.isNotEmpty, 'automatic receipt');
    expect(session.requests, isEmpty);
    expect(
      await File(session.inbox.single.source.path).readAsBytes(),
      orderedEquals(bytes),
    );
    if (emulator) {
      expect(tester.binding.lifecycleState, AppLifecycleState.paused);
      await android('received');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.resumed,
        'Android return',
      );
      offscreen = false;
      await tester.pumpAndSettle();
      final received = find
          .descendant(
            of: find.ancestor(
              of: find.text('Recently received'),
              matching: find.byType(Panel),
            ),
            matching: find.text('auto.bin'),
          )
          .hitTestable();
      await tester.dragUntilVisible(
        received,
        find.byType(ListView),
        const Offset(0, -160),
      );
      expect(received, findsOneWidget);
      final privateCopy = File(session.inbox.single.source.path);
      final exported = File('/sdcard/000FossDropFixture/auto.bin');
      for (final stage in ['save-cancel', 'save-copy']) {
        expect(await exported.exists(), isFalse);
        await tapVisible(find.byTooltip('Save a copy'));
        offscreen = true;
        await android(stage);
        await until(
          () => tester.binding.lifecycleState == AppLifecycleState.resumed,
          'return from $stage',
        );
        offscreen = false;
        await tester.pumpAndSettle();
        expect(session.inbox.single.source.path, privateCopy.path);
        expect(await privateCopy.readAsBytes(), orderedEquals(bytes));
        if (stage == 'save-cancel') {
          expect(session.message, isNot('Saved auto.bin'));
          expect(await exported.exists(), isFalse);
        }
      }
      await until(() => session.message == 'Saved auto.bin', 'save receipt');
      expect(await exported.readAsBytes(), orderedEquals(bytes));
      await session.clearRecent();
      expect(session.inbox, isEmpty);
      expect(await privateCopy.exists(), isFalse);
      expect(await exported.readAsBytes(), orderedEquals(bytes));
      await exported.delete();
      debugPrint(
        'Android Save a copy: cancelled without writing, then saved all ${bytes.length} bytes and verified them after clearing the inbox',
      );
    } else {
      session.background.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await session.clearRecent();
    }
    if (emulator) {
      session.policy(session.peers[route.pin]!, false);
      await session.settingsSaved;
      offscreen = true;
      await android('notice-home');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.paused,
        'Home before notification actions',
      );
      for (final action in ['decline', 'accept']) {
        final name = 'notice-$action.png';
        peer.call([
          'send',
          identity,
          '127.0.0.1',
          '${session.discovery.port}',
          photo.path,
          name,
        ]);
        await until(
          () => session.requests.isNotEmpty,
          'image notification: $action',
        );
        expect(session.requests.values.single.label, name);
        expect(session.inbox, isEmpty);
        await android('notice-$action');
        if (action == 'decline') {
          expect((await event('failed'))[2], contains('declined'));
          expect(session.inbox, isEmpty);
          expect(await folder.list().isEmpty, isTrue);
        } else {
          await event('sent');
          await until(
            () => session.inbox.isNotEmpty,
            'notification image receipt',
          );
          final accepted = session.inbox.single.source;
          expect(accepted.name, name);
          expect(await File(accepted.path).readAsBytes(), orderedEquals(png));
        }
        expect(session.requests, isEmpty);
        expect(tester.binding.lifecycleState, AppLifecycleState.paused);
      }
      await android('notice-received');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.resumed,
        'return after notification actions',
      );
      offscreen = false;
      await session.clearRecent();
      debugPrint(
        'Android notification actions: declined and accepted images while paused; accepted bytes matched',
      );
    }
    await session.background.setEnabled(false);
    expect(session.background.enabled, isFalse);
    if (emulator) {
      await android('disabled');
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.byTooltip('Appearance').hitTestable(),
        find.byType(ListView),
        const Offset(0, 160),
      );
      await tapVisible(find.byTooltip('Appearance'));
      await tester.pumpAndSettle();
      await choose('System');
      for (final (mode, scheme) in [
        ('light', lightOcean),
        ('dark', ocean),
        ('light', lightOcean),
      ]) {
        await android('appearance-$mode');
        await until(() => colors(settings) == scheme, 'Android theme $mode');
      }
      final system = await AppAppearance.load();
      expect(system.mode, ThemeMode.system);
      expect(system.palette, AppPalette.ocean);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(colors(find.byType(Home)), lightOcean);
      debugPrint(
        'Android appearance: System followed light → dark → light and kept Ocean',
      );

      Future<void> resume(String stage) async {
        await until(
          () => tester.binding.lifecycleState == AppLifecycleState.resumed,
          stage,
        );
        offscreen = false;
        await tester.pumpAndSettle();
        expect(session.background.enabled, isTrue, reason: session.message);
      }

      Future<void> receiverSetting(String title, String stage) async {
        final button = find.text(title);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        final driver = android('receiver-$stage');
        offscreen = true;
        await tester.tap(button.hitTestable());
        await driver;
        await resume(stage);
      }

      for (final decision in ['deny', 'allow']) {
        final denied = decision == 'deny';
        await session.background.setEnabled(true);
        expect(session.background.enabled, isTrue, reason: session.message);
        await tester.pumpAndSettle();
        await receiverSetting('Unrestricted battery', decision);
        if (denied) {
          await receiverSetting('Ongoing notification', 'channel-off');
        }
        offscreen = true;
        await android('receiver-home-$decision');
        await until(
          () => tester.binding.lifecycleState == AppLifecycleState.paused,
          'pause after battery $decision',
        );
        final name = 'battery-$decision.bin';
        peer.call([
          'send',
          identity,
          '127.0.0.1',
          '${session.discovery.port}',
          source.path,
          name,
        ]);
        await until(() => session.requests.isNotEmpty, 'offer after $decision');
        expect(session.requests.values.single.label, name);
        expect(session.inbox, isEmpty);
        expect(tester.binding.lifecycleState, AppLifecycleState.paused);
        await android('receiver-offer-$decision');
        await resume('return after battery $decision');
        expect(find.text(name), findsOneWidget);
        if (denied) {
          await tester.tap(find.text('Decline'));
          expect((await event('failed'))[2], contains('declined'));
          expect(await folder.list().isEmpty, isTrue);
          await tester.pumpAndSettle();
          await receiverSetting('Ongoing notification', 'channel-on');
        } else {
          await tester.tap(find.text('Accept'));
          await event('sent');
          await until(() => session.inbox.isNotEmpty, 'battery receipt');
          final file = session.inbox.single.source;
          expect(file.name, name);
          expect(await File(file.path).readAsBytes(), orderedEquals(bytes));
          await session.clearRecent();
        }
        expect(session.requests, isEmpty);
        expect(session.inbox, isEmpty);
        await session.background.setEnabled(false);
        expect(session.background.enabled, isFalse);
        await android('receiver-stopped');
      }
      debugPrint(
        'Android receiver Settings: offer with ongoing category off after battery denial, then restored category and verified bytes after grant',
      );
    }
    session.remove(session.peers[route.pin]!);
    await event('removed');
    await session.settingsSaved;
    if (emulator) {
      expect(session.peers, isEmpty);
      expect(session.background.enabled, isFalse);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 1000));
      await tester.pumpAndSettle();
      session.select(Source.local(sample.path));
      await tester.pumpAndSettle();
      final direct = find.text('Send directly by QR');
      expect(direct, findsNothing);
      session.enableOptical(true);
      await tester.pumpAndSettle();
      await tapVisible(direct);
      await tester.pumpAndSettle();
      Future<void> displayAction(String name, {bool up = false}) async {
        final button = find.text(name);
        await tester.dragUntilVisible(
          button.hitTestable(),
          find.byType(ListView),
          Offset(0, up ? 160 : -160),
        );
        await tapVisible(button);
        await tester.pumpAndSettle();
      }

      final mono = await readDisplayedFile(tester, false);
      expect(mono.name, p.basename(sample.path));
      expect(mono.bytes, orderedEquals(opticalBytes));
      await displayAction('Pause display');
      expect(find.text('Display paused'), findsOneWidget);
      offscreen = true;
      await android('optical-home');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.paused,
        'Home while file QR paused',
      );
      await android('optical-return');
      await until(
        () => tester.binding.lifecycleState == AppLifecycleState.resumed,
        'return to file QR',
      );
      offscreen = false;
      await tester.pumpAndSettle();
      expect(find.text('Display paused'), findsOneWidget);
      expect(find.textContaining('Looping blocks'), findsNothing);
      await displayAction('Multicolour', up: true);
      expect(find.text('Display paused'), findsOneWidget);
      await displayAction('Resume display');
      final colour = await readDisplayedFile(tester, true);
      expect(colour.id, mono.id);
      expect(colour.name, mono.name);
      expect(colour.bytes, orderedEquals(opticalBytes));
      await displayAction('Close');
      expect(find.byType(OpticalSend), findsNothing);
      expect(session.sharing!.path, sample.path);
      expect(session.transfers, isEmpty);
      expect(session.peers, isEmpty);
      expect(session.inbox, isEmpty);
      debugPrint(
        'Android file QR: read all ${mono.bytes.length} bytes from unpaired monochrome and multicolour display pixels; pause survived Home and return',
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
    debugPrint('Native session: verified background receipt and peer removal');
  });

  if (emulator) {
    // Finish the sharing test and dispose both native peers before Settings.
    testWidgets('Android update permission and installer cancellation', (
      tester,
    ) async {
      await verifyAndroidInstaller(tester, android);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('Android installed-base delta, ABI fallback and cancellation', (
      tester,
    ) async {
      await verifyAndroidDeltas(tester, android);
    });
  }
}
