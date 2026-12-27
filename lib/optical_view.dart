// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import 'files.dart';
import 'optical.dart';
import 'session.dart';

class OpticalSend extends StatefulWidget {
  const OpticalSend(this.session, this.peer, this.source, {super.key});
  final Session session;
  final Peer peer;
  final Source source;

  @override
  State<OpticalSend> createState() => _OpticalSendState();
}

class _OpticalSendState extends State<OpticalSend> with WidgetsBindingObserver {
  OpticalStream? _stream;
  Timer? _timer;
  Uint8List? _modules;
  String? _message;
  int _next = 0, _shown = 0;
  bool _colour = false, _busy = false, _paused = false, _visible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_trustChanged);
    unawaited(_prepare());
  }

  void _trustChanged() {
    if (!widget.session.canUseOptical(widget.peer))
      _stop('Recipient is no longer available.');
  }

  void _stop(String message) {
    _timer?.cancel();
    setState(() {
      _message = message;
      _modules = null;
      _stream = null;
    });
  }

  Future<void> _prepare() async {
    try {
      widget.session.checkName(widget.source.name);
      final stream = await OpticalStream.prepare(
        widget.source.path,
        widget.source.name,
        widget.peer.opticalKey!,
        widget.session.pin,
        widget.peer.pin,
      );
      if (!mounted || !widget.session.canUseOptical(widget.peer)) return;
      _stream = stream;
      _timer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(_advance()),
      );
      await _advance();
    } on FormatException catch (error) {
      if (mounted) _stop(error.message);
    } catch (_) {
      if (mounted)
        _stop('Could not prepare the file. Check its name and access.');
    }
  }

  Future<void> _advance() async {
    final stream = _stream;
    if (stream == null) return;
    if (DateTime.now().isAfter(stream.expires)) {
      _stop('Display expired. Close and start again.');
      return;
    }
    if (_busy || _paused || !_visible) return;
    _busy = true;
    final colour = _colour;
    final first = _next;
    final frames = [
      for (var i = 0; i < (colour ? 3 : 1); i++)
        stream.frame((first + i) % stream.count),
    ];
    try {
      final modules = await renderOpticalFrame(frames);
      if (!mounted ||
          _stream != stream ||
          colour != _colour ||
          !_visible ||
          _paused ||
          DateTime.now().isAfter(stream.expires)) {
        return;
      }
      setState(() {
        _shown = first;
        _next = first + frames.length >= stream.count
            ? 0
            : first + frames.length;
        _modules = modules;
      });
    } catch (_) {
      if (mounted) _stop('Could not render the optical frame.');
    } finally {
      _busy = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _visible = state == AppLifecycleState.resumed;
      if (!_visible) _modules = null;
    });
  }

  @override
  void dispose() {
    widget.session.removeListener(_trustChanged);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Display file QR')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 450),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                '${widget.source.name} → ${widget.peer.name}',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              if (_message case final message?)
                Text(message, textAlign: TextAlign.center)
              else ...[
                const Text(
                  'On the receiving Android device, open Scan file QR and choose this sender. Keep this display open until the receiver verifies the file.',
                  textAlign: TextAlign.center,
                ),
                SwitchListTile(
                  title: const Text('Multicolour'),
                  subtitle: const Text('Use the same mode on the scanner.'),
                  value: _colour,
                  onChanged: _stream == null
                      ? null
                      : (value) => setState(() {
                          _colour = value;
                          _modules = null;
                          _next = 0;
                        }),
                ),
                RepaintBoundary(
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: _modules != null
                        ? CustomPaint(painter: _Modules(_modules!))
                        : const Center(child: Text('Preparing frames…')),
                  ),
                ),
                if (_stream != null && _modules != null)
                  Text(
                    'Looping blocks ${_shown + 1}–${min(_shown + (_colour ? 3 : 1), _stream!.count)} of ${_stream!.count} · No delivery receipt',
                    textAlign: TextAlign.center,
                  ),
              ],
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  if (_stream != null)
                    TextButton(
                      onPressed: () => setState(() => _paused = !_paused),
                      child: Text(_paused ? 'Resume display' : 'Pause display'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Modules extends CustomPainter {
  const _Modules(this.modules);
  final Uint8List modules;
  static const _colours = [
    Color(0xffffffff),
    Color(0xff00ffff),
    Color(0xffff00ff),
    Color(0xff0000ff),
    Color(0xffffff00),
    Color(0xff00ff00),
    Color(0xffff0000),
    Color(0xff000000),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final side = sqrt(modules.length).round();
    final cell = (min(size.width, size.height) / (side + 8)).floorToDouble();
    final left = ((size.width - side * cell) / 2).floorToDouble();
    final top = ((size.height - side * cell) / 2).floorToDouble();
    final paint = Paint()..isAntiAlias = false;
    canvas.drawRect(Offset.zero & size, paint..color = _colours[0]);
    for (var row = 0; row < side; row++) {
      for (var col = 0; col < side; col++) {
        final value = modules[row * side + col];
        if (value != 0) {
          canvas.drawRect(
            Rect.fromLTWH(left + col * cell, top + row * cell, cell, cell),
            paint..color = _colours[value],
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Modules oldDelegate) => oldDelegate.modules != modules;
}

class OpticalScan extends StatefulWidget {
  const OpticalScan(this.session, this.peer, {super.key});
  final Session session;
  final Peer peer;

  @override
  State<OpticalScan> createState() => _OpticalScanState();
}

Future<bool> reviewOptical(
  BuildContext context,
  Peer peer,
  OpticalFile file,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Accept file QR?'),
        content: Text(
          'From ${peer.name}\n${file.name} · ${fileSize(file.bytes.length)}\nChecksum verified',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Decline'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Accept'),
          ),
        ],
      ),
    ) ??
    false;

class _OpticalScanState extends State<OpticalScan> with WidgetsBindingObserver {
  var _collector = OpticalCollector();
  Future<void> _cameraTask = Future.value();
  CameraController? _camera;
  OpticalFile? _file;
  String? _error;
  final _interval = Stopwatch()..start();
  bool _colour = false, _decoding = false, _saving = false, _visible = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_trustChanged);
    _syncCamera();
  }

  void _trustChanged() {
    if (!widget.session.canUseOptical(widget.peer) && _error == null) {
      setState(() {
        _error = 'Sender is no longer available.';
        _file = null;
        _collector = OpticalCollector();
      });
      _syncCamera();
    }
  }

  void _syncCamera() {
    final token = ++_generation;
    _cameraTask = _cameraTask.then((_) async {
      if (token != _generation) return;
      final previous = _camera;
      _camera = null;
      if (mounted && previous != null) setState(() {});
      CameraController? next;
      try {
        await previous?.dispose();
        if (!mounted ||
            token != _generation ||
            !_visible ||
            _file != null ||
            _error != null ||
            !widget.session.canUseOptical(widget.peer))
          return;
        final cameras = await availableCameras();
        if (token != _generation || !mounted) return;
        if (cameras.isEmpty)
          throw CameraException('NoCamera', 'No camera found');
        final camera =
            cameras
                .where((item) => item.lensDirection == CameraLensDirection.back)
                .firstOrNull ??
            cameras.first;
        next = CameraController(
          camera,
          ResolutionPreset.high,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.yuv420,
        );
        await next.initialize();
        if (token != _generation || !mounted) return;
        await next.startImageStream((image) => unawaited(_scan(image, token)));
        if (token != _generation || !mounted) return;
        final active = next;
        setState(() => _camera = active);
        next = null;
      } catch (_) {
        if (mounted && token == _generation)
          setState(
            () => _error = 'Could not start the camera. Check camera permission and try again.',
          );
      } finally {
        try {
          await next?.dispose();
        } catch (_) {
          // The activity may have detached during camera setup.
        }
      }
    });
  }

  Future<void> _scan(CameraImage image, int token) async {
    if (!mounted ||
        token != _generation ||
        !_visible ||
        _decoding ||
        _file != null ||
        _error != null ||
        _interval.elapsedMilliseconds < 120)
      return;
    _interval.reset();
    _decoding = true;
    try {
      final colour = _colour;
      final collector = _collector;
      final width = image.width, height = image.height;
      final planes = <OpticalPlane>[
        for (final plane in (colour ? image.planes : image.planes.take(1)))
          (
            bytes: plane.bytes,
            row: plane.bytesPerRow,
            pixel: plane.bytesPerPixel ?? 1,
          ),
      ];
      final packets = await readOpticalFrame(width, height, planes, colour);
      if (!mounted || token != _generation || collector != _collector) return;
      final before = collector.done;
      for (final packet in packets) {
        if (collector.add(packet)) {
          final file = await collector.open(
            widget.peer.opticalKey!,
            widget.peer.pin,
            widget.session.pin,
          );
          if (!mounted || token != _generation || collector != _collector)
            return;
          setState(() => _file = file);
          _syncCamera();
          await _save();
          return;
        }
      }
      if (before != collector.done) setState(() {});
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(
        () => _error = error is FormatException
            ? error.message
            : 'Could not verify the file. Check the sender and scan again.',
      );
      _syncCamera();
    } finally {
      _decoding = false;
    }
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.session.receiveOptical(
        widget.peer,
        file,
        confirm: () => mounted
            ? reviewOptical(context, widget.peer, file)
            : Future.value(false),
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted)
        setState(() {
          _file = null;
          _error = error is FormatException ? error.message : 'Could not save the verified file. Check available space and device settings.';
        });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reset() {
    setState(() {
      _collector = OpticalCollector();
      _error = widget.session.canUseOptical(widget.peer)
          ? null
          : 'Sender is no longer available.';
    });
    _syncCamera();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state == AppLifecycleState.resumed;
    _syncCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.session.removeListener(_trustChanged);
    _syncCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Scan file QR')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Sender: ${widget.peer.name}', textAlign: TextAlign.center),
            if (_error case final error?) ...[
              const SizedBox(height: 16),
              Text(error, textAlign: TextAlign.center),
              TextButton(onPressed: _reset, child: const Text('Try again')),
            ] else if (_file != null) ...[
              const SizedBox(height: 16),
              const Text(
                'File verified. Checking receive settings…',
                textAlign: TextAlign.center,
              ),
            ] else ...[
              SwitchListTile(
                title: const Text('Multicolour'),
                value: _colour,
                onChanged: (value) => setState(() => _colour = value),
              ),
              if (_camera case final camera?)
                CameraPreview(camera)
              else
                const Center(child: Text('Opening camera…')),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: _collector.total == 0
                    ? 0
                    : _collector.done / _collector.total,
              ),
              Text(
                _collector.total == 0
                    ? 'Centre the whole QR in the preview.'
                    : '${_collector.done} of ${_collector.total} blocks received',
                textAlign: TextAlign.center,
              ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  if (_collector.done > 0)
                    TextButton(
                      onPressed: _reset,
                      child: const Text('Restart scan'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
