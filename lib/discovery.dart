// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

bool privateIp(String address) {
  final ip = InternetAddress.tryParse(address);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254);
}

final pinPattern = RegExp(r'^[0-9a-f]{64}$');
final codePattern = RegExp(r'^[0-9]{8}$');

class Endpoint {
  const Endpoint(this.pin, this.name, this.ip, this.port);
  final String pin, name, ip;
  final int port;
  List<String> get address => [pin, ip, '$port'];

  factory Endpoint.manual(String input, {String pin = 'manual', String? name}) {
    final parts = input.trim().split(':');
    final port = int.tryParse(parts.last, radix: 10);
    if (parts.length != 2 ||
        !privateIp(parts.first) ||
        !RegExp(r'^[0-9]{1,5}$').hasMatch(parts.last) ||
        port == null ||
        port < 1 ||
        port > 65535) {
      throw const FormatException(
        'Enter a private IPv4 address and port, e.g. 192.168.1.42:43123.',
      );
    }
    return Endpoint(pin, name ?? parts.first, parts.first, port);
  }
}

class Invite {
  const Invite(this.pin, this.code);
  final String pin, code;

  String get payload => 'fossdrop:1:$pin:$code';

  static Invite parse(String data) {
    final fields = data.split(':');
    if (fields.length != 4 ||
        fields[0] != 'fossdrop' ||
        fields[1] != '1' ||
        !pinPattern.hasMatch(fields[2]) ||
        !codePattern.hasMatch(fields[3])) {
      throw const FormatException('Choose a valid pairing QR.');
    }
    return Invite(fields[2], fields[3]);
  }
}

/// TXT records are routing hints only. The native engine checks the full TLS
/// pin before the PAKE handshake or sending file metadata to this endpoint.
class Discovery {
  Discovery(this.pin, this.name, this.port, this.changed);
  final String pin, name;
  final int port;
  final void Function() changed;
  static const serviceType = '_fossdrop._tcp';
  final _services = <String, Endpoint>{};
  final manual = <String, Endpoint>{};
  final bluetooth = <String, Endpoint>{};
  final addresses = <String>[];
  Map<String, Endpoint> get nearby => {
    ...bluetooth,
    for (final e in _services.values) e.pin: e,
    ...manual,
  };
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _browser;
  StreamSubscription<BonsoirDiscoveryEvent>? _events;
  bool refreshing = false, active = false, _closed = false;
  bool _paused = false, _again = false;

  void setPaused(bool paused) {
    if (_closed || _paused == paused) return;
    _paused = paused;
    if (refreshing) {
      _again = true;
    } else {
      unawaited(refresh(keepManual: true));
    }
  }

  Future<void> refresh({bool keepManual = false}) async {
    if (refreshing || _closed) return;
    refreshing = true;
    active = false;
    _services.clear();
    if (!keepManual) manual.clear();
    changed();
    try {
      await _stop();
      if (_closed || _paused) return;
      addresses.clear();
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        );
        for (final interface in interfaces) {
          for (final ip in interface.addresses) {
            if (privateIp(ip.address)) addresses.add('${ip.address}:$port');
          }
        }
      } catch (_) {
        /* Some Android builds restrict interface enumeration. */
      }
      if (_closed) return;
      changed();
      final service = BonsoirService(
        name: name,
        type: serviceType,
        port: port,
        attributes: {'v': '1', 'id': pin, 'name': name},
      );
      final broadcast = _broadcast = BonsoirBroadcast(
        service: service,
        printLogs: false,
      );
      await broadcast.initialize();
      if (_closed) return;
      await broadcast.start();
      if (_closed) return;
      final browser = _browser = BonsoirDiscovery(
        type: serviceType,
        printLogs: false,
      );
      await browser.initialize();
      if (_closed) return;
      _events = browser.eventStream!.listen(
        (event) {
          final s = event.service;
          if (s == null) return;
          if (event is BonsoirDiscoveryServiceLostEvent) {
            if (_services.remove(s.name) != null) changed();
            return;
          }
          if (event is BonsoirDiscoveryServiceFoundEvent &&
              s.hostAddresses.isEmpty) {
            unawaited(
              s.resolve(browser.serviceResolver).catchError((Object _) {}),
            );
            return;
          }
          final id = s.attributes['id'];
          final label = s.attributes['name'] ?? s.name;
          final address = s.hostAddresses.where(privateIp).firstOrNull;
          if (id == null ||
              !pinPattern.hasMatch(id) ||
              id == pin ||
              s.attributes['v'] != '1' ||
              label.isEmpty ||
              label.length > 64 ||
              label.contains(
                RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'),
              ) ||
              address == null ||
              s.port <= 0 ||
              s.port > 65535 ||
              _services.length >= 128)
            return;
          _services[s.name] = Endpoint(id, label, address, s.port);
          changed();
        },
        onError: (Object _) {
          active = false;
          changed();
        },
      );
      await browser.start();
      active = true;
    } catch (_) {
      active = false;
    } finally {
      refreshing = false;
      if (_closed) {
        await _stop();
      } else if (_again) {
        _again = false;
        unawaited(refresh(keepManual: true));
      } else {
        changed();
      }
    }
  }

  Future<void> _stop() async {
    try {
      await _events?.cancel();
    } catch (_) {}
    _events = null;
    try {
      await _browser?.stop();
    } catch (_) {}
    try {
      await _broadcast?.stop();
    } catch (_) {}
    _browser = null;
    _broadcast = null;
  }

  void close() {
    _closed = true;
    if (!refreshing) unawaited(_stop());
  }
}
