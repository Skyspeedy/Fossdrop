// SPDX-License-Identifier: Apache-2.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/discovery.dart';
import 'package:fossdrop/radios.dart';

void main() {
  final self = '11' * 32;
  final peer = 'ab' * 32;
  final trusted = {peer: 'Phone'};
  final bytes = beacon(peer, '192.168.49.2', 45678);

  test('BLE is an untrusted hint for exactly one paired key', () {
    expect(bytes.length, 10);
    expect(resolveBeacon(bytes, trusted, self)?.address, [peer, '192.168.49.2', '45678']);
    expect(resolveBeacon(bytes, {}, self), isNull);
    expect(resolveBeacon(bytes, trusted, peer), isNull);
    expect(resolveBeacon(bytes, {...trusted, 'abababab${'cd' * 28}': 'Duplicate'}, self), isNull);
    expect(resolveBeacon(bytes.sublist(1), trusted, self), isNull);
    expect(resolveBeacon(Uint8List.fromList(bytes)..[4] = 8, trusted, self), isNull);
    expect(resolveBeacon(Uint8List.fromList(bytes)..fillRange(8, 10, 0), trusted, self), isNull);
  });

  testWidgets('no implicit start; manual wins; hints expire and stop clears them', (tester) async {
    const channel = MethodChannel('org.fossdrop/radios');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'direct') throw PlatformException(code: 'denied');
      return null;
    });
    final discovery = Discovery(self, 'Local', 4321, () {});
    final notices = <String?>[];
    final radios = Radios(discovery, () => trusted, notices.add);
    Future<void> hint() => messenger.handlePlatformMessage(channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall('hint', bytes)), (_) {});
    await hint();
    expect(calls, isEmpty);
    expect(discovery.nearby, isEmpty);
    await radios.command('ble', '192.168.49.1');
    await hint();
    expect(discovery.nearby[peer]?.pin, peer);
    discovery.manual[peer] = Endpoint(peer, 'Phone', '10.0.0.1', 5555);
    expect(discovery.nearby[peer]?.ip, '10.0.0.1');
    await tester.pump(const Duration(seconds: 16));
    expect(discovery.bluetooth, isEmpty);
    expect(discovery.nearby[peer]?.ip, '10.0.0.1');
    await hint();
    await radios.command('stopBle');
    expect(discovery.bluetooth, isEmpty);
    await radios.command('direct');
    expect(radios.direct, isFalse);
    expect(notices, isNotEmpty);
    radios.close();
    discovery.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
}
