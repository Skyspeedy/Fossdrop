// SPDX-License-Identifier: Apache-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/discovery.dart';

void main() {
  test(
    'manual routes require a private address and an explicit valid port',
    () {
      for (final bad in [
        'example.org:80',
        '192.168.1.5',
        '8.8.8.8:1234',
        '172.32.0.1:443',
        '10.0.0.1:0',
        '10.0.0.1:65536',
        '10.0.0.1:0xff',
        '10.0.0.1:+80',
        '127.0.0.1:3000',
      ]) {
        expect(() => Endpoint.manual(bad), throwsFormatException);
      }
      final route = Endpoint.manual('172.31.2.3:39123');
      expect(route.address, ['manual', '172.31.2.3', '39123']);
    },
  );
  test('QR preserves the complete public key pin and leading zeroes', () {
    final pin = 'ab' * 32;
    final payload = Invite(pin, '00001982').payload;
    expect(Invite.parse(payload).pin, pin);
    expect(Invite.parse(payload).code, '00001982');
    expect(() => Invite.parse('$payload:extra'), throwsFormatException);
    expect(
      () => Invite.parse('fossdrop:1:manual:00001982'),
      throwsFormatException,
    );
  });
}
