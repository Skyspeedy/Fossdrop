// SPDX-License-Identifier: Apache-2.0
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_updates.dart';

class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  final _updates = AndroidUpdates();
  AndroidRelease? _release;
  bool _busy = false, _downloaded = false;
  double? _progress;
  String? _status;

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await work();
    } catch (error) {
      if (mounted) {
        setState(() {
          if (error is PlatformException && error.code == 'identity') {
            _downloaded = false;
          }
          _status = switch (error) {
            UpdateFailure(:final message) => message,
            PlatformException(:final message) =>
              message ?? 'Android could not prepare the update.',
            _ => 'Could not complete the update check or download. Try again.',
          };
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _check() => _run(() async {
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
      setState(() => _progress = 0);
      await _updates.download(release, (value) {
        if (mounted) setState(() => _progress = value);
      });
      if (!mounted) return;
      setState(() => _downloaded = true);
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
                'Android build ${release.version} · ${(release.size / (1024 * 1024)).toStringAsFixed(1)} MiB',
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
          if (_status case final status?) ListTile(title: Text(status)),
        ],
      ),
    ),
  );
}
