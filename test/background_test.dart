// SPDX-License-Identifier: Apache-2.0
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/background.dart';

void main() {
  const channel = MethodChannel('org.fossdrop/background');
  const codec = StandardMethodCodec();
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Background background;
  final calls = <MethodCall>[];
  final decisions = <String>[];
  final notices = <String>[];
  bool allowed = true;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    calls.clear();
    decisions.clear();
    notices.clear();
    allowed = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'enable') return allowed;
      if (call.method == 'disable') return true;
      return null;
    });
    background = Background(() {}, (_) {}, (job, yes) {
      decisions.add('$job:$yes');
      background.dismiss(job);
    }, notices.add);
  });
  tearDown(() {
    background.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> respond(String id, bool yes) => messenger.handlePlatformMessage(
    channel.name,
    codec.encodeMethodCall(MethodCall('respond', {'job': id, 'yes': yes})),
    (_) {},
  );

  testWidgets('hidden offers use one decision per job and dismiss on return', (
    tester,
  ) async {
    await background.start();
    background.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await background.setEnabled(true);
    background.offer('1', 'Phone', 'private.pdf', '1 KB');
    expect(calls.map((c) => c.method), ['enable']);
    background.didChangeAppLifecycleState(AppLifecycleState.paused);
    background.offer('2', 'PC', 'notes.txt', '3 KB');
    expect(calls.last.arguments['body'], 'notes.txt · 3 KB');
    await respond('1', false);
    await respond('1', true);
    await respond('other', true);
    expect(decisions, ['1:false']);
    background.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(calls.last.method, 'dismiss');
    expect(calls.last.arguments['job'], '2');
    background.didChangeAppLifecycleState(AppLifecycleState.hidden);
    await respond('2', true);
    expect(decisions, ['1:false', '2:true']);
    background.result('2', 'File received', 'notes.txt');
    expect(calls.last.method, 'result');
    await background.setEnabled(false);
    background.offer('3', 'PC', 'secret.txt', '4 KB');
    await respond('3', true);
    expect(calls.last.method, 'disable');
    expect(decisions, ['1:false', '2:true']);
  });

  testWidgets('denied permission leaves background receiving disabled', (
    tester,
  ) async {
    allowed = false;
    await background.start();
    await background.setEnabled(true);
    expect(background.enabled, isFalse);
    expect(notices, isNotEmpty);
    background.didChangeAppLifecycleState(AppLifecycleState.paused);
    background.offer('4', 'Phone', 'local.txt', '1 KB');
    await respond('4', true);
    expect(decisions, isEmpty);
    expect(calls.map((c) => c.method), ['enable']);
  });

  testWidgets('restricted startup leaves offers pending for a manual retry', (
    tester,
  ) async {
    var restricted = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method != 'enable') return null;
      if (restricted) throw PlatformException(code: 'restricted');
      return true;
    });
    await background.start();
    await background.setEnabled(true);
    expect(background.enabled, isFalse);
    expect(background.busy, isFalse);
    expect(notices.single, contains('battery settings'));
    background.didChangeAppLifecycleState(AppLifecycleState.paused);
    background.offer('5', 'Phone', 'sample.txt', '2 KB');
    await respond('5', true);
    expect(decisions, isEmpty);
    expect(calls.map((c) => c.method), ['enable']);

    restricted = false;
    background.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await background.setEnabled(true);
    expect(background.enabled, isTrue);
    background.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(calls.last.method, 'offer');
    expect(calls.last.arguments['job'], '5');
  });
}
