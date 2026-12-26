// SPDX-License-Identifier: Apache-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fossdrop/discovery.dart';
import 'package:fossdrop/engine.dart';
import 'package:fossdrop/files.dart';
import 'package:fossdrop/main.dart';
import 'package:fossdrop/session.dart';

class _Recorder implements Engine {
  final commands = <List<String>>[];
  @override
  List<String> call(List<String> fields) {
    commands.add(fields);
    return [fields.first == 'invite' ? '00123456' : '1'];
  }

  @override
  void close() {}
}

void main() {
  final other = 'ab' * 32;
  late _Recorder engine;
  late Session session;

  setUp(() {
    engine = _Recorder();
    session = Session(engine, 'Desk', 'cd' * 32, 34567);
  });
  tearDown(() => session.dispose());

  Future<void> home(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: Home('FossDrop', session)));
    await tester.pumpAndSettle();
  }

  testWidgets('selection sends only when a paired destination is chosen', (
    tester,
  ) async {
    session.peers[other] = Peer(other, 'Phone');
    session.discovery.manual[other] = Endpoint(
      other,
      'Phone',
      '10.0.0.2',
      4321,
    );
    await home(tester);
    expect(find.text('Nearby devices'), findsOneWidget);
    expect(find.text('Recently received'), findsOneWidget);
    session.select(const Source('/test/report.pdf', 'report.pdf'));
    await tester.pump();
    expect(engine.commands, isEmpty);
    expect(find.text('Choose a device'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(ListTile), matching: find.text('Send')),
    );
    await tester.pump();
    expect(engine.commands.single, [
      'send',
      other,
      '10.0.0.2',
      '4321',
      '/test/report.pdf',
      'report.pdf',
    ]);
    expect(session.sharing, isNull);
    expect(find.text('Cancel'), findsOneWidget);
  });

  testWidgets('incoming offer shows sender, name and size before acceptance', (
    tester,
  ) async {
    session.peers[other] = Peer(other, 'Phone');
    session.requests['2'] = Request('2', other, 'report.pdf', '2.5 MB', false);
    await home(tester);
    expect(find.text('File from Phone'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('2.5 MB'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(engine.commands, isEmpty);
    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(engine.commands.single, ['reply', '2', 'no']);
    expect(find.byType(RequestPopup), findsNothing);
    expect(session.inbox, isEmpty);
  });

  testWidgets('invitation can be withdrawn and manual join preserves zeroes', (
    tester,
  ) async {
    await home(tester);
    await tester.ensureVisible(find.text('Pair device'));
    await tester.tap(find.text('Pair device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show QR and code'));
    await tester.pumpAndSettle();
    expect(find.text('0012 3456'), findsOneWidget);
    await tester.tap(find.text('Cancel invitation'));
    await tester.pumpAndSettle();
    expect(engine.commands.last, ['withdraw']);
    await tester.tap(find.text('Connect by IP address'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '192.168.0.8:4567');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '0000 6189');
    await tester.tap(find.text('Pair'));
    await tester.pump();
    expect(engine.commands.last, [
      'pair',
      'manual',
      '192.168.0.8',
      '4567',
      '00006189',
    ]);
  });
}
