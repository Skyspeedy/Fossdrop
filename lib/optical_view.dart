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
  const OpticalSend(this.session, this.source, {super.key});
  final Session session;
  final Source source;

  @override
  State<OpticalSend> createState() => _OpticalSendState();
}

class _OpticalSendState extends State<OpticalSend> with WidgetsBindingObserver {
  OpticalStream? _stream;
  Timer? _timer;
  Timer? _expiry;
  Uint8List? _modules;
  String? _message;
  int _next = 0, _shown = 0, _generation = 0;
  bool _colour = false, _busy = false, _paused = false, _visible = true;
  int _cadenceMs = 200;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _visible = binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    unawaited(_prepare());
  }

  void _stop(String message) {
    _timer?.cancel();
    _expiry?.cancel();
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
      );
      if (!mounted) return;
      _stream = stream;
      _expiry = Timer(stream.expires.difference(DateTime.now()), _expire);
      setState(() {});
      _syncDisplay();
    } on FormatException catch (error) {
      if (mounted) _stop(error.message);
    } catch (_) {
      if (mounted)
        _stop('Could not prepare the file. Check its name and access.');
    }
  }

  void _expire() => _stop('Display expired. Close and start again.');

  void _syncDisplay({bool immediate = true}) {
    _timer?.cancel();
    final stream = _stream;
    if (stream == null) return;
    if (!DateTime.now().isBefore(stream.expires)) {
      _expire();
      return;
    }
    if (!_visible || _paused) return;
    _timer = Timer.periodic(
      Duration(milliseconds: _cadenceMs),
      (_) => unawaited(_advance()),
    );
    if (immediate) unawaited(_advance());
  }

  String _estimatePass(int blocks) {
    final frames = _colour ? (blocks + 2) ~/ 3 : blocks;
    final seconds = (frames * _cadenceMs / 1000).ceil();
    final minutes = seconds ~/ 60;
    final remainder = seconds % 60;
    return minutes == 0 ? '${remainder}s' : '${minutes}m ${remainder}s';
  }

  Future<void> _advance() async {
    final stream = _stream;
    if (stream == null) return;
    if (!DateTime.now().isBefore(stream.expires)) {
      _expire();
      return;
    }
    if (_busy || _paused || !_visible) return;
    _busy = true;
    final token = _generation;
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
          token != _generation ||
          !DateTime.now().isBefore(stream.expires)) {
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
      if (mounted && _stream == stream && token == _generation) {
        _stop('Could not render the optical frame.');
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (visible == _visible) return;
    setState(() {
      _visible = visible;
      _generation++;
      if (!_visible) _modules = null;
    });
    _syncDisplay();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Send directly by QR')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 450),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text(widget.source.name, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              if (_message case final message?)
                Text(message, textAlign: TextAlign.center)
              else ...[
                const Text(
                  'On the receiving Android device, open Receive by QR. No pairing or network is needed. Anyone who can see the QR can read the file, so use it only with someone you trust.',
                  textAlign: TextAlign.center,
                ),
                SwitchListTile(
                  title: const Text('Multicolour'),
                  subtitle: const Text('Use the same mode on the scanner.'),
                  value: _colour,
                  onChanged: _stream == null
                      ? null
                      : (value) {
                          setState(() {
                            _colour = value;
                            _modules = null;
                            _next = 0;
                            _generation++;
                          });
                          _syncDisplay();
                        },
                ),
                DropdownButtonFormField<int>(
                  key: ValueKey(_cadenceMs),
                  initialValue: _cadenceMs,
                  decoration: const InputDecoration(labelText: 'Display speed'),
                  items: const [
                    DropdownMenuItem(
                      value: 350,
                      child: Text('Careful · 350 ms per frame'),
                    ),
                    DropdownMenuItem(
                      value: 200,
                      child: Text('Balanced · 200 ms per frame'),
                    ),
                    DropdownMenuItem(
                      value: 120,
                      child: Text('Fast · 120 ms per frame'),
                    ),
                  ],
                  onChanged: _stream == null
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() => _cadenceMs = value);
                          _syncDisplay(immediate: false);
                        },
                ),
                RepaintBoundary(
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: _modules != null
                        ? CustomPaint(painter: _Modules(_modules!))
                        : Center(
                            child: Text(
                              _paused ? 'Display paused' : 'Preparing frames…',
                            ),
                          ),
                  ),
                ),
                if (_stream != null && _modules != null)
                  Text(
                    'Looping blocks ${_shown + 1}–${min(_shown + (_colour ? 3 : 1), _stream!.count)} of ${_stream!.count} · No delivery receipt',
                    textAlign: TextAlign.center,
                  ),
                if (_stream != null)
                  Text(
                    'Estimated one-pass display time: ${_estimatePass(_stream!.count)}. Camera retries can take longer.',
                    textAlign: TextAlign.center,
                  ),
              ],
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  if (_stream != null)
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _paused = !_paused;
                          _generation++;
                          if (_paused) _modules = null;
                        });
                        _syncDisplay();
                      },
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
  const OpticalScan(this.session, {super.key});
  final Session session;

  @override
  State<OpticalScan> createState() => _OpticalScanState();
}

Future<bool> reviewOptical(BuildContext context, OpticalFile file) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Accept file QR?'),
        content: Text(
          'Nearby device · ${file.name} · ${fileSize(file.bytes.length)}\nChecksum matched; sender identity is not verified.',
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
  int _profileSamples = 0;
  double? _decodeAverageMs;
  String? _cameraResolution;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _visible = binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    _syncCamera();
  }

  void _syncCamera() {
    final token = ++_generation;
    _cameraTask = _cameraTask.then((_) async {
      if (token != _generation) return;
      final previous = _camera;
      _camera = null;
      _cameraResolution = null;
      if (mounted && previous != null) setState(() {});
      CameraController? next;
      try {
        await previous?.dispose();
        if (!mounted ||
            token != _generation ||
            !_visible ||
            _file != null ||
            _error != null)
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
        Object? lastError;
        for (final preset in const [
          ResolutionPreset.high,
          ResolutionPreset.medium,
          ResolutionPreset.low,
        ]) {
          final candidate = CameraController(
            camera,
            preset,
            enableAudio: false,
            imageFormatGroup: ImageFormatGroup.yuv420,
          );
          try {
            await candidate.initialize();
            if (token != _generation || !mounted) {
              next = candidate; // Released by the finally block.
              return;
            }
            await candidate.startImageStream(
              (image) => unawaited(_scan(image, token)),
            );
            next = candidate;
            break;
          } catch (error) {
            lastError = error;
            await candidate.dispose();
            if (token != _generation || !mounted) return;
            if (error is CameraException && error.code == 'CameraAccessDenied')
              rethrow;
          }
        }
        if (next == null)
          throw lastError ?? StateError('No supported camera resolution');
        if (token != _generation || !mounted) return;
        final size = next.value.previewSize;
        if (size != null) {
          _cameraResolution = '${size.width.round()} × ${size.height.round()}';
        }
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
        _camera == null ||
        _decoding ||
        _file != null ||
        _error != null ||
        _interval.elapsedMilliseconds < _sampleIntervalMs)
      return;
    _interval.reset();
    _decoding = true;
    try {
      final colour = _colour;
      final collector = _collector;
      final before = collector.done;
      if (collector.total == 0 || before < collector.total) {
        final planes = <OpticalPlane>[
          for (final plane in (colour ? image.planes : image.planes.take(1)))
            (
              bytes: plane.bytes,
              row: plane.bytesPerRow,
              pixel: plane.bytesPerPixel ?? 1,
            ),
        ];
        final packets = await readOpticalFrame(
          image.width,
          image.height,
          planes,
          colour,
        );
        if (!mounted ||
            token != _generation ||
            collector != _collector ||
            colour != _colour)
          return;
        final elapsed = _interval.elapsedMilliseconds;
        _decodeAverageMs = _decodeAverageMs == null
            ? elapsed.toDouble()
            : (_decodeAverageMs! * .75 + elapsed * .25);
        _profileSamples++;
        for (final packet in packets) {
          if (collector.add(packet)) break;
        }
      }
      // Recheck completed data after a pause during verification; duplicates
      // cannot trigger completion a second time.
      if (collector.total > 0 && collector.done == collector.total) {
        final file = await collector.open();
        if (!mounted || token != _generation || collector != _collector) return;
        setState(() => _file = file);
        _syncCamera();
        await _save();
        return;
      }
      if (before != collector.done || _profileSamples == 5) setState(() {});
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(
        () => _error = error is FormatException
            ? error.message
            : 'Could not verify the file. Check the QR and scan again.',
      );
      _syncCamera();
    } finally {
      _decoding = false;
    }
  }

  int get _sampleIntervalMs =>
      ((_decodeAverageMs ?? 50) * .4).round().clamp(25, 140);

  String? get _speedRecommendation {
    if (_profileSamples < 5 || _decodeAverageMs == null) return null;
    if (_decodeAverageMs! < 45)
      return 'Scanner profile: fast. Sender can try Fast (120 ms/frame).';
    if (_decodeAverageMs! > 110)
      return 'Scanner profile: limited. Ask sender to use Careful (350 ms/frame) and monochrome.';
    return 'Scanner profile: balanced. Ask sender to use Balanced (200 ms/frame).';
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.session.receiveOptical(
        file,
        confirm: () =>
            mounted ? reviewOptical(context, file) : Future.value(false),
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
      _error = null;
      _resetProfile();
    });
    _syncCamera();
  }

  void _resetProfile() {
    _profileSamples = 0;
    _decodeAverageMs = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) _resetProfile();
    _syncCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Receive by QR')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Sender identity is not verified.',
              textAlign: TextAlign.center,
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 16),
              Text(error, textAlign: TextAlign.center),
              TextButton(onPressed: _reset, child: const Text('Try again')),
            ] else if (_file != null) ...[
              const SizedBox(height: 16),
              const Text(
                'Checksum matched. Checking receive settings…',
                textAlign: TextAlign.center,
              ),
            ] else ...[
              SwitchListTile(
                title: const Text('Multicolour'),
                value: _colour,
                onChanged: (value) => setState(() {
                  _colour = value;
                  _resetProfile();
                }),
              ),
              if (_speedRecommendation case final recommendation?)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(recommendation, textAlign: TextAlign.center),
                  ),
                ),
              if (_cameraResolution case final resolution?)
                Text(
                  'Camera profile · $resolution pixels',
                  textAlign: TextAlign.center,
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
