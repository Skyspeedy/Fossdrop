// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_updates.dart';

class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> with WidgetsBindingObserver {
  final _updates = AndroidUpdates();
  AndroidRelease? _release;
  bool _busy = false, _downloaded = false;
  double? _progress;
  String? _status;
  UpdateCancellation? _cancellation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancellation?.cancel();
    // Native cleanup leaves the URI available while Android's installer owns it.
    unawaited(_updates.cleanup().catchError((_) => false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy && _downloaded) {
      unawaited(_refreshDownload());
    }
  }

  Future<void> _refreshDownload() async {
    final release = _release;
    if (release == null) return;
    var exists = false;
    try {
      exists = await _updates.exists(release);
    } catch (_) {
      /* Replaced APK. */
    }
    if (mounted && _release == release && !_busy && !exists) {
      setState(() {
        _downloaded = false;
        _status = 'Installer closed. The downloaded APK has been removed.';
      });
    }
  }

  Future<void> _cancel() async {
    if (_busy) {
      _cancellation?.cancel();
    } else {
      await _run(() async {
        if (!await _updates.cleanup()) {
          throw const UpdateFailure(
            'Finish or cancel the Android installer first.',
          );
        }
        if (mounted)
          setState(() {
            _downloaded = false;
            _status = 'Update cancelled. Downloaded files removed.';
          });
      });
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await work();
    } catch (error) {
      var removed = true;
      try {
        removed = await _updates.cleanup();
      } catch (_) {
        removed = false;
      }
      if (mounted) {
        setState(() {
          _downloaded = false;
          _status = switch (error) {
            UpdateCancelled() => 'Update cancelled. Downloaded files removed.',
            UpdateFailure(:final message) => message,
            PlatformException(:final message) =>
              message ?? 'Android could not prepare the update.',
            _ => 'Could not complete the update check or download. Try again.',
          };
          if (!removed)
            _status =
                '$_status Restart FossDrop to retry removing the update cache.';
        });
      }
    } finally {
      _cancellation = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _check() => _run(() async {
    if (!await _updates.cleanup())
      throw const UpdateFailure('Finish the Android installer first.');
    setState(() {
      _release = null;
      _downloaded = false;
    });
    final release = await _updates.check();
    if (mounted) {
      setState(() {
        _release = release;
        _status = release == null ? 'FossDrop is up to date.' : null;
      });
    }
  });

  Future<void> _install(AndroidRelease release) => _run(() async {
    if (!_downloaded) {
      final token = _cancellation = UpdateCancellation();
      setState(() => _progress = 0);
      await _updates.download(
        release,
        (value) {
          if (mounted) setState(() => _progress = value);
        },
        cancellation: token,
        status: (message) {
          if (mounted) setState(() => _status = message);
        },
      );
      if (!mounted) return;
      token.check();
      setState(() {
        _downloaded = true;
        _cancellation = null;
      });
    }
    final opened = await _updates.install(release);
    if (mounted) {
      setState(
        () => _status = opened ? 'Confirm the update in Android’s installer.' : 'Allow FossDrop to install apps in Android Settings, then return and tap Open installer.',
      );
    }
  });

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('App updates')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          const Text(
            'FossDrop contacts GitHub only when you check for updates or download one.',
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _check,
            icon: const Icon(Icons.refresh),
            label: const Text('Check for updates'),
          ),
          if (_release case final release?) ...[
            ListTile(
              title: Text(
                'Update available: ${release.label}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                'Android build ${release.version}\n'
                'Full universal APK: ${formatUpdateSize(release.full.size)}\n'
                '${release.splits.entries.map((e) => '${e.key} APK: ${formatUpdateSize(e.value.size)}').join('\n')}'
                '${release.splits.isEmpty ? 'ABI APKs: not available' : ''}\n'
                'Patch: ${release.patch == null ? 'not available for this install' : formatUpdateSize(release.patch!.size)}\n'
                'Selected: ${release.patch == null ? (release.abi ?? 'universal') : 'patch'}; '
                'complete APK fallback: ${formatUpdateSize(release.size)}',
              ),
            ),
            FilledButton(
              onPressed: _busy ? null : () => _install(release),
              child: Text(
                _downloaded ? 'Open installer' : 'Download and install',
              ),
            ),
          ],
          if (_busy) LinearProgressIndicator(value: _progress),
          if ((_busy && _cancellation != null) || (!_busy && _downloaded))
            TextButton(onPressed: _cancel, child: const Text('Cancel update')),
          if (_status case final status?) ListTile(title: Text(status)),
        ],
      ),
    ),
  );
}
