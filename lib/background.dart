// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A single session owns the channel, even when the Flutter view is detached.
/// Only the session can authorize a pending file request; pairing is UI-only.
class Background with WidgetsBindingObserver {
  Background(this.changed, this.listening, this.respond, this.notice);

  static const _channel = MethodChannel('org.fossdrop/background');
  static const _store = FlutterSecureStorage();
  static const _key = 'fossdrop.background.v1';
  final VoidCallback changed;
  final ValueChanged<bool> listening;
  final void Function(String job, bool yes) respond;
  final ValueChanged<String> notice;
  final _offers = <String, Map<String, String>>{};
  bool enabled = false, busy = false;
  bool _hidden = false, _started = false;

  Future<void> start() async {
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (!_started) return;
      if (call.method == 'respond' && enabled) {
        final job = call.arguments['job'] as String;
        if (_offers.containsKey(job))
          respond(job, call.arguments['yes'] == true);
      } else if (call.method == 'stopped' && enabled) {
        enabled = false;
        _sync();
        notice(
          'Background receiving stopped. Enable it again while the app is open.',
        );
      }
    });
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null) didChangeAppLifecycleState(state);
    try {
      if (await _store.read(key: _key) == 'on' && _started) {
        await setEnabled(true, restore: true);
      }
    } catch (_) {
      notice('Could not read background receiving preferences.');
    }
  }

  Future<void> setEnabled(bool value, {bool restore = false}) async {
    if (!_started || busy || value == enabled) return;
    busy = true;
    changed();
    try {
      final ok = await _channel.invokeMethod<bool>(
        value ? 'enable' : 'disable',
        {'restore': restore},
      );
      if (!_started) return;
      if (ok != true) {
        notice(
          Platform.isAndroid
              ? 'Allow notifications in Android settings, then enable background receiving again.'
              : 'Could not start the system tray. Keep the window open to receive.',
        );
        return;
      }
      enabled = value;
      _sync();
      if (!restore) {
        await _store.write(key: _key, value: value ? 'on' : 'off');
      }
    } on PlatformException catch (error) {
      notice(switch (error.code) {
        'restricted' => 'Android restricts FossDrop in the background. Check its battery settings and try again.',
        'start' => 'Could not start background receiving. Try again while FossDrop is open.',
        _ => 'Could not apply or save the background receiving setting.',
      });
    } catch (_) {
      notice('Could not apply or save the background receiving setting.');
    } finally {
      busy = false;
      changed();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // An Android permission dialog or notification shade alone isn't a stop.
    if (state == AppLifecycleState.inactive && Platform.isAndroid) return;
    final hidden = state != AppLifecycleState.resumed;
    if (_hidden == hidden) return;
    _hidden = hidden;
    _sync();
  }

  void _sync() {
    if (Platform.isAndroid) listening(enabled || !_hidden);
    if (!enabled) return;
    for (final offer in _offers.values) {
      _post(_hidden ? 'offer' : 'dismiss', offer);
    }
  }

  void offer(String job, String sender, String name, String size) {
    final data = _offers[job] = {
      'job': job,
      'title': 'File from $sender',
      'body': '$name · $size',
    };
    if (enabled && _hidden) _post('offer', data);
  }

  void dismiss(String job) {
    final data = _offers.remove(job);
    if (enabled && data != null) _post('dismiss', data);
  }

  void result(String job, String title, String detail) {
    if (enabled && _hidden) {
      _post('result', {'job': job, 'title': title, 'body': detail});
    }
  }

  void _post(String method, Map<String, String> data) {
    unawaited(
      _channel.invokeMethod<void>(method, data).catchError((Object _) {
        if (_started) notice('Could not display a transfer notification.');
      }),
    );
  }

  void close() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    if (enabled || busy) _post('disable', {});
  }
}
