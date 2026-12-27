// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'discovery.dart';

// Ten bytes fit alongside a 128-bit service UUID and flags in legacy BLE.
// The short identifier is a lookup hint only, never a trust credential.
Uint8List beacon(String pin, String ip, int port) {
  if (!pinPattern.hasMatch(pin) || !privateIp(ip) || port < 1 || port > 65535) {
    throw const FormatException('Invalid Bluetooth endpoint');
  }
  return Uint8List.fromList([
    for (var i = 0; i < 8; i += 2) int.parse(pin.substring(i, i + 2), radix: 16),
    ...InternetAddress(ip).rawAddress,
    port >> 8, port & 255,
  ]);
}

Endpoint? resolveBeacon(Uint8List bytes, Map<String, String> trusted, String self) {
  if (bytes.length != 10) return null;
  final id = bytes.take(4).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  if (self.startsWith(id)) return null;
  final matches = trusted.keys.where((pin) => pin.startsWith(id));
  if (matches.length != 1) return null;
  final ip = bytes.sublist(4, 8).join('.');
  final port = bytes[8] * 256 + bytes[9];
  if (port == 0 || !privateIp(ip)) return null;
  return Endpoint(matches.single, trusted[matches.single]!, ip, port);
}

class Radios {
  Radios(this.discovery, this.trusted, this.notice) {
    _channel.setMethodCallHandler(_event);
  }

  static const _channel = MethodChannel('org.fossdrop/radios');
  final Discovery discovery;
  final Map<String, String> Function() trusted;
  final void Function(String?) notice;
  final _expiry = <String, Timer>{};
  bool ble = false, direct = false, busy = false, _closed = false;
  String? groupIp;
  String status = '';
  Map<String, String> peers = {};

  Future<void> _event(MethodCall call) async {
    if (_closed) return;
    switch (call.method) {
      case 'hint':
        if (!ble || call.arguments is! Uint8List) return;
        final route = resolveBeacon(call.arguments as Uint8List, trusted(), discovery.pin);
        if (route == null) return;
        final old = discovery.bluetooth[route.pin];
        _expiry.remove(route.pin)?.cancel();
        _expiry[route.pin] = Timer(const Duration(seconds: 15), () {
          _expiry.remove(route.pin);
          discovery.bluetooth.remove(route.pin);
          discovery.changed();
        });
        if (old?.ip == route.ip && old?.port == route.port) return;
        discovery.bluetooth[route.pin] = route;
      case 'bleStopped':
        _clearBle();
        if (call.arguments is String) notice(call.arguments as String);
      case 'directStopped':
        _clearDirect();
        if (call.arguments is String) notice(call.arguments as String);
      case 'peers':
        if (!direct) return;
        peers = Map<String, String>.from(call.arguments as Map);
      case 'status':
        if (!direct) return;
        status = call.arguments as String;
      case 'group':
        if (!direct) return;
        peers = {};
        final ip = call.arguments as String?;
        groupIp = ip != null && privateIp(ip) ? ip : null;
        status = 'Connected. Pair or send using the address on the other device.';
        unawaited(discovery.refresh(keepManual: true));
    }
    discovery.changed();
  }

  void _clearBle() {
    ble = false;
    for (final timer in _expiry.values) {
      timer.cancel();
    }
    _expiry.clear();
    discovery.bluetooth.clear();
  }

  void _clearDirect() {
    direct = false;
    groupIp = null;
    status = '';
    peers = {};
  }

  Future<void> command(String method, [String? address]) async {
    if (_closed || busy) return;
    busy = true;
    discovery.changed();
    try {
      Object? data = address;
      if (method == 'ble') {
        data = beacon(discovery.pin, address!, discovery.port);
        ble = true;
      } else if (method == 'direct') {
        direct = true;
      }
      await _channel.invokeMethod<void>(method, data);
      if (method == 'stopBle') _clearBle();
      if (method == 'stopDirect') _clearDirect();
    } catch (_) {
      if (method == 'ble') _clearBle();
      if (method == 'direct') _clearDirect();
      if (!_closed) notice('Check radio support, permissions and device settings. LAN sharing is still available.');
    } finally {
      busy = false;
      if (!_closed) discovery.changed();
    }
  }

  void close() {
    _closed = true;
    _channel.setMethodCallHandler(null);
    if (ble) unawaited(_channel.invokeMethod<void>('stopBle').catchError((Object _) {}));
    if (direct) unawaited(_channel.invokeMethod<void>('stopDirect').catchError((Object _) {}));
    _clearBle();
    _clearDirect();
  }
}
