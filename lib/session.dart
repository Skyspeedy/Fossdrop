// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'background.dart';
import 'discovery.dart';
import 'engine.dart';
import 'files.dart';
import 'optical.dart';
import 'radios.dart';

class Peer {
  const Peer(this.pin, this.name, {this.auto = false, this.opticalKey});
  final String pin, name;
  final bool auto;
  final String? opticalKey;
  Map<String, Object> toJson() => {
    'pin': pin,
    'name': name,
    'auto': auto,
    if (opticalKey != null) 'optical': opticalKey!,
  };
}

class Request {
  const Request(this.job, this.pin, this.label, this.detail, this.pairing);
  final String job, pin, label, detail;
  final bool pairing;
}

class Transfer {
  Transfer(
    this.job,
    this.peer,
    this.name,
    this.status, {
    this.source,
    this.size = 0,
  });
  final String job, name, peer;
  final Source? source;
  int size, done = 0;
  String status;
  bool active = true, failed = false, resumed = false;
  bool get sending => source != null;
}

class Received {
  const Received(this.source, this.size, this.modified);
  final Source source;
  final int size;
  final DateTime modified;
}

class Session extends ChangeNotifier {
  static const _store = FlutterSecureStorage();
  static const _contactsKey = 'fossdrop.peers.v1';
  static const _identityKey = 'fossdrop.identity.v1';
  static const _textPolicyKey = 'fossdrop.text-policy.v1';
  final peers = <String, Peer>{};
  final transfers = <String, Transfer>{};
  final requests = <String, Request>{};
  final pairingJobs = <String, String>{};
  final inbox = <Received>[];
  final _joining = <String, Endpoint>{};
  String? message;
  String? code;
  Source? sharing;
  List<Source> sharingBatch = [];
  final _pendingBatch = Queue<Source>();
  String? _batchPeer, _batchJob;
  int _failedBatchSequence = 0;
  int get pendingBatchCount => _pendingBatch.length;
  late final Directory _drafts;
  bool opticalEnabled = false;
  bool autoAcceptText = true;
  bool _savingOptical = false;
  bool pairing = false;
  bool _disposed = false;
  final _elapsed = Stopwatch();
  int remaining = 0;
  Timer? _timer;
  Future<void> _saving = Future.value();
  Future<void> get settingsSaved => _saving;
  final Engine _engine;
  final String name, pin;
  late final Discovery discovery;
  late final Background background;
  Radios? radios;

  Session(this._engine, this.name, this.pin, int port) {
    discovery = Discovery(pin, name, port, _change);
    background = Background(
      _change,
      (listen) {
        _engine.call(['listen', listen ? 'on' : 'off']);
        discovery.setPaused(!listen);
      },
      (job, yes) {
        final request = requests[job];
        if (request != null && !request.pairing) reply(request, yes);
      },
      notice,
    );
  }

  static Future<Session> open() async {
    final root = p.join(
      (await getApplicationSupportDirectory()).path,
      'FossDropData',
    );
    final saved = await _store.read(key: _identityKey);
    final identity = saved == null
        ? null
        : jsonDecode(saved) as Map<String, dynamic>;
    final suffix = Random.secure()
        .nextInt(65536)
        .toRadixString(16)
        .padLeft(4, '0')
        .toUpperCase();
    final os = Platform.isAndroid
        ? 'Android'
        : Platform.isWindows
        ? 'Windows'
        : 'Linux';
    final name = identity?['name'] as String? ?? '$os $suffix';
    final engine = Engine(root, name, identity?['key'] as String? ?? '');
    try {
      final info = engine.call(['info']);
      final model = Session(engine, name, info[0], int.parse(info[1]));
      model.autoAcceptText = await _store.read(key: _textPolicyKey) != 'ask';
      engine.call(['textPolicy', model.autoAcceptText ? 'auto' : 'ask']);
      model._drafts = Directory(p.join(root, 'Drafts'));
      if (await model._drafts.exists()) {
        await model._drafts.delete(recursive: true);
      }
      if (identity == null) {
        await _store.write(
          key: _identityKey,
          value: jsonEncode({'name': model.name, 'key': info[2]}),
        );
      } else {
        final contacts = await _store.read(key: _contactsKey);
        if (contacts != null) {
          final data = jsonDecode(contacts) as Map<String, dynamic>;
          if (data['owner'] == model.pin) {
            for (final entry in data['devices'] as List) {
              final peer = Peer(
                entry['pin'],
                entry['name'],
                auto: entry['auto'] == true,
                opticalKey: entry['optical'] as String?,
              );
              model._engine.call([
                'trust',
                peer.pin,
                peer.auto ? 'auto' : 'ask',
              ]);
              model.peers[peer.pin] = peer;
            }
          }
        }
      }
      final received = Directory(p.join(root, 'Inbox'));
      await for (final folder in received.list(followLinks: false)) {
        if (folder is! Directory) continue;
        await for (final entry in folder.list(followLinks: false)) {
          if (entry is File) {
            final stat = await entry.stat();
            model.inbox.add(
              Received(Source.local(entry.path), stat.size, stat.modified),
            );
          }
        }
      }
      model.inbox.sort((a, b) => b.modified.compareTo(a.modified));
      if (Platform.isAndroid) {
        model.radios = Radios(
          model.discovery,
          () => {for (final peer in model.peers.values) peer.pin: peer.name},
          model.notice,
        );
        platform.setMethodCallHandler((call) async {
          if (call.method == 'share') {
            await model._shared(call.arguments as Map<Object?, Object?>);
          } else if (call.method == 'error') {
            model.notice('Could not read the shared file.');
          }
        });
        final pending = await platform.invokeMapMethod<Object?, Object?>(
          'ready',
        );
        if (pending != null) await model._shared(pending);
      }
      await model.background.start();
      model._timer = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) => model._poll(),
      );
      unawaited(model.discovery.refresh());
      return model;
    } catch (_) {
      if (Platform.isAndroid) platform.setMethodCallHandler(null);
      engine.close();
      rethrow;
    }
  }

  void _change() {
    if (!_disposed) notifyListeners();
  }

  void notice(String? text) {
    message = text;
    _change();
  }

  void _persist() {
    final value = jsonEncode({'owner': pin, 'devices': peers.values.toList()});
    _saving = _saving
        .then((_) => _store.write(key: _contactsKey, value: value))
        .catchError((Object _) {
          notice(
            'Could not save device settings. Unlock the system keyring and retry before closing.',
          );
        });
  }

  void _poll() {
    var updated = false;
    if (code != null) {
      final seconds = max(0, 120 - _elapsed.elapsed.inSeconds);
      if (remaining != seconds) {
        remaining = seconds;
        if (remaining == 0) {
          code = null;
          message = 'Invitation expired. Show a new QR and code to try again.';
        }
        updated = true;
      }
    }
    for (var i = 0; i < 64; ++i) {
      final e = _engine.call(['poll']);
      if (e.isEmpty) break;
      updated = true;
      final job = e[1];
      final transfer = transfers[job];
      switch (e.first) {
        case 'expired':
          code = null;
          message = 'Invitation used or expired.';
        case 'confirm':
          message = null;
          pairingJobs[job] = 'Compare both screens';
          requests[job] = Request(job, e[2], e[3], e[4], true);
        case 'paired':
          peers[e[2]] = Peer(e[2], e[3], opticalKey: e[4]);
          final route = _joining.remove(job);
          if (route != null &&
              (route.pin == 'manual' || discovery.nearby[e[2]] == null)) {
            discovery.manual[e[2]] = Endpoint(e[2], e[3], route.ip, route.port);
          }
          _persist();
          pairingJobs.remove(job);
          requests.remove(job);
          showPairing(false);
          message = 'Paired with ${e[3]}';
        case 'removed':
          peers.remove(e[2]);
          discovery.bluetooth.remove(e[2]);
          discovery.manual.remove(e[2]);
          requests.removeWhere((id, request) {
            if (request.pin != e[2]) return false;
            background.dismiss(id);
            return true;
          });
          _persist();
        case 'offer':
          final sender = peers[e[2]];
          if (sender == null) {
            _engine.call(['reply', job, 'no']);
            continue;
          }
          requests[job] = Request(
            job,
            e[2],
            e[3],
            fileSize(int.parse(e[4])),
            false,
          );
          background.offer(job, sender.name, e[3], requests[job]!.detail);
        case 'begin':
          final row = transfers.putIfAbsent(
            job,
            () => Transfer(job, e[2], e[4], 'Receiving'),
          );
          row.status = row.sending ? 'Sending' : 'Receiving';
          row.size = int.parse(e[5]);
          row.done = int.parse(e[6]);
          row.resumed = row.done > 0;
        case 'progress':
          transfer?.done = int.parse(e[2]);
        case 'stage':
          transfer?.status = e[2];
          if (pairingJobs.containsKey(job)) pairingJobs[job] = e[2];
        case 'received':
        case 'sent':
          transfers.remove(job);
          if (e.first == 'received') {
            inbox.insert(
              0,
              Received(Source(e[3], e[2]), transfer?.size ?? 0, DateTime.now()),
            );
            message = 'Received ${e[2]} · Checksum verified';
            background.result(
              job,
              'File received',
              '${e[2]} · Checksum verified',
            );
          } else {
            unawaited(transfer?.source?.discardDraft());
            message = '${transfer?.name ?? 'File'} sent · Checksum verified';
          }
        case 'failed':
          _joining.remove(job);
          background.dismiss(job);
          requests.remove(job);
          if (pairingJobs.remove(job) != null) {
            message = e[2];
          } else if (transfer != null && transfer.active) {
            transfer.active = false;
            transfer.failed = true;
            transfer.status = e[2];
            if (!transfer.sending) {
              background.result(
                job,
                'Transfer interrupted',
                '${transfer.name} · ${e[2]}',
              );
            }
          } else if (e[2] != 'Declined' && e[2] != 'Cancelled') {
            message = e[2];
          }
      }
      if (_batchJob == job && (e.first == 'sent' || e.first == 'failed')) {
        _batchJob = null;
      }
    }
    if (_batchPeer != null && _batchJob == null) {
      _advanceBatch();
      updated = true;
    }
    if (updated) _change();
  }

  void showPairing(bool open) {
    pairing = open;
    message = null;
    if (!open) {
      for (final job in pairingJobs.keys) {
        cancel(job);
        requests.remove(job);
      }
      pairingJobs.clear();
      _joining.clear();
      code = null;
      _engine.call(['withdraw']);
    }
    _change();
  }

  void withdraw() {
    code = null;
    _engine.call(['withdraw']);
    _change();
  }

  void invite() {
    message = null;
    code = _engine.call(['invite']).single;
    remaining = 120;
    _elapsed
      ..reset()
      ..start();
    _change();
  }

  void join(Invite invite, {Endpoint? manual}) {
    if (!pairing || pairingJobs.isNotEmpty || code != null) return;
    if (invite.pin == pin || peers.containsKey(invite.pin)) {
      notice(
        invite.pin == pin
            ? 'This is your own device.'
            : 'Already paired with this device.',
      );
      return;
    }
    final peer = manual ?? discovery.nearby[invite.pin];
    if (peer == null) {
      notice('Device not found on this network. Refresh and try again.');
      return;
    }
    if (!codePattern.hasMatch(invite.code)) {
      notice('Enter all eight digits.');
      return;
    }
    try {
      final job = _engine.call([
        'pair',
        invite.pin,
        peer.ip,
        '${peer.port}',
        invite.code,
      ]).single;
      message = null;
      _joining[job] = peer;
      pairingJobs[job] = 'Connecting to ${peer.name}';
      _change();
    } catch (error) {
      notice('$error');
    }
  }

  void reply(Request request, bool yes) {
    if (requests.remove(request.job) == null) return;
    background.dismiss(request.job);
    _engine.call(['reply', request.job, yes ? 'yes' : 'no']);
    _change();
  }

  void cancel(String job) => _engine.call(['cancel', job]);

  void dismiss(String job, {bool resume = false}) {
    final source = transfers.remove(job)?.source;
    if (resume) {
      select(source);
      return;
    }
    unawaited(source?.discardDraft());
    _change();
  }

  Future<void> _shared(Map<Object?, Object?> data) async {
    final text = data['text'];
    if (text is String) {
      await selectText(text);
    } else {
      select(Source.android(data));
    }
  }

  Future<void> selectText(String value) async {
    try {
      final draft = await Source.text(_drafts, value);
      if (_disposed) {
        await draft.discardDraft();
      } else {
        select(draft);
      }
    } on FormatException catch (error) {
      notice(error.message);
    } on FileSystemException {
      notice('Could not prepare text. Check free space.');
    }
  }

  void select(Source? source) {
    if (sharing != source) unawaited(sharing?.discardDraft());
    sharingBatch = [];
    sharing = source;
    _change();
  }

  void selectMany(List<Source> sources) {
    if (sharing != null) unawaited(sharing!.discardDraft());
    sharing = null;
    sharingBatch = List.unmodifiable(sources);
    _change();
  }

  void route(Endpoint endpoint) {
    if (!peers.containsKey(endpoint.pin)) return;
    discovery.manual[endpoint.pin] = endpoint;
    message =
        'Using ${endpoint.ip}:${endpoint.port} for ${endpoint.name} until refresh.';
    _change();
  }

  void checkName(String name) {
    try {
      _engine.call(['checkName', name]);
    } on StateError {
      throw const FormatException('Unsupported file name.');
    }
  }

  void enableOptical(bool value) {
    opticalEnabled = value;
    _change();
  }

  Directory get _opticalHistory =>
      Directory(p.join(_drafts.parent.path, 'OpticalHistory'));

  File _opticalReceipt(OpticalFile file) =>
      File(p.join(_opticalHistory.path, file.id));

  Future<void> checkOptical(OpticalFile file) async {
    if (!opticalEnabled || _disposed) {
      throw StateError('Enable optical file transfer on this device first.');
    }
    checkName(file.name);
    if (DateTime.now().isAfter(file.expires)) {
      throw const FormatException(
        'Optical transfer expired. Ask the sender to start again.',
      );
    }
    if (await _opticalReceipt(file).exists()) {
      throw const FormatException(
        'This optical transfer was already received.',
      );
    }
  }

  Future<bool> receiveOptical(
    OpticalFile file, {
    required Future<bool> Function() confirm,
  }) async {
    await checkOptical(file);
    if (!await confirm()) return false;
    if (_savingOptical) throw StateError('Already saving an optical file.');
    _savingOptical = true;
    final receipt = _opticalReceipt(file);
    Directory? stage;
    var reserved = false;
    try {
      await checkOptical(file);
      await _opticalHistory.create(recursive: true);
      final cutoff = DateTime.now().subtract(
        opticalLifetime + const Duration(minutes: 2),
      );
      await for (final entry in _opticalHistory.list(followLinks: false)) {
        if (entry is File && (await entry.lastModified()).isBefore(cutoff)) {
          await entry.delete();
        }
      }
      await _drafts.create(recursive: true);
      stage = await _drafts.createTemp('qr-');
      await File(p.join(stage.path, file.name))
          .writeAsBytes(file.bytes, flush: true);
      await checkOptical(file);
      // Reserve the nonce before publishing the file, including across restarts.
      await receipt.create(exclusive: true);
      reserved = true;
      final dest = p.join(_drafts.parent.path, 'Inbox', p.basename(stage.path));
      await stage.rename(dest);
      stage = null;
      reserved = false;
      inbox.insert(
        0,
        Received(
          Source.local(p.join(dest, file.name)),
          file.bytes.length,
          DateTime.now(),
        ),
      );
      notice('Received ${file.name} · Checksum matched');
      return true;
    } finally {
      try {
        if (reserved) await receipt.delete();
        if (stage != null) await stage.delete(recursive: true);
      } finally {
        _savingOptical = false;
      }
    }
  }

  Future<void> clearRecent() async {
    for (final item in inbox.toList()) {
      final file = File(item.source.path);
      try {
        if (await file.exists()) await file.delete();
        inbox.remove(item);
        await file.parent.delete();
      } on FileSystemException {
        message = 'Some private copies could not be removed.';
      }
    }
    _change();
  }

  void policy(Peer peer, bool automatic) {
    final current = peers[peer.pin];
    if (current == null) return;
    _engine.call(['policy', peer.pin, automatic ? 'auto' : 'ask']);
    peers[peer.pin] = Peer(
      current.pin,
      current.name,
      auto: automatic,
      opticalKey: current.opticalKey,
    );
    _persist();
    _change();
  }

  void setAutoAcceptText(bool enabled) {
    final policy = enabled ? 'auto' : 'ask';
    _engine.call(['textPolicy', policy]);
    autoAcceptText = enabled;
    _saving = _saving
        .then((_) => _store.write(key: _textPolicyKey, value: policy))
        .catchError(
          (Object _) => notice('Could not save the text receive setting.'),
        );
    _change();
  }

  void remove(Peer peer) {
    final endpoint = discovery.nearby[peer.pin];
    _engine.call([
      'forget',
      ...?endpoint?.address,
      if (endpoint == null) peer.pin,
    ]);
    discovery.manual.remove(peer.pin);
    discovery.bluetooth.remove(peer.pin);
    peers.remove(peer.pin);
    _persist();
    _change();
  }

  String _startSend(String pin, Source source) {
    final endpoint = discovery.nearby[pin];
    if (endpoint == null || !peers.containsKey(pin)) {
      throw StateError('Device offline. Refresh and retry.');
    }
    final job = _engine.call([
      'send',
      ...endpoint.address,
      source.path,
      source.name,
    ]).single;
    message = null;
    transfers[job] = Transfer(
      job,
      pin,
      source.name,
      'Calculating checksum',
      source: source,
    );
    return job;
  }

  void send(String pin, Source source) {
    try {
      _startSend(pin, source);
      if (sharing == source) sharing = null;
      _change();
    } catch (error) {
      notice(_sendError(error));
    }
  }

  String _sendError(Object error) => switch (error) {
    StateError() => error.message,
    FormatException() => error.message,
    _ => '$error',
  };

  void sendMany(String pin) {
    if (sharingBatch.isEmpty) return;
    if (_batchPeer != null) {
      notice('Finish or cancel the current batch before sending another.');
      return;
    }
    try {
      // Start before clearing the selection so a busy or offline error leaves it intact.
      _batchJob = _startSend(pin, sharingBatch.first);
    } catch (error) {
      notice(_sendError(error));
      return;
    }
    _batchPeer = pin;
    _pendingBatch.addAll(sharingBatch.skip(1));
    sharingBatch = [];
    _change();
  }

  void _advanceBatch() {
    final pin = _batchPeer!;
    if (_pendingBatch.isEmpty) {
      _batchPeer = null;
      return;
    }
    final source = _pendingBatch.removeFirst();
    try {
      _batchJob = _startSend(pin, source);
    } catch (error) {
      final reason = _sendError(error);
      // Stop this batch on a launch error; leave the unsent files available
      // for an explicit retry, without waiting for the device to reappear.
      _pendingBatch.addFirst(source);
      if (sharing == null && sharingBatch.isEmpty) {
        sharingBatch = List.unmodifiable(_pendingBatch);
      } else {
        for (final file in _pendingBatch) {
          final id = 'batch-${++_failedBatchSequence}';
          transfers[id] = Transfer(id, pin, file.name, reason, source: file)
            ..active = false
            ..failed = true;
        }
      }
      _pendingBatch.clear();
      _batchPeer = null;
      message = reason;
    }
  }

  void cancelPendingBatch() {
    for (final source in _pendingBatch) {
      unawaited(source.discardDraft());
    }
    _pendingBatch.clear();
    _change();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    background.close();
    radios?.close();
    if (Platform.isAndroid) platform.setMethodCallHandler(null);
    discovery.close();
    _engine.close();
    unawaited(sharing?.discardDraft());
    sharingBatch = [];
    for (final source in _pendingBatch) {
      unawaited(source.discardDraft());
    }
    _pendingBatch.clear();
    for (final row in transfers.values) {
      unawaited(row.source?.discardDraft());
    }
    super.dispose();
  }
}
