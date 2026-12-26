// SPDX-License-Identifier: Apache-2.0
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _Start = Pointer<Void> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _Call = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _Stop = Void Function(Pointer<Void>);

/// All socket, disk and digest work happens on native worker threads. Each
/// call copies the response before the next call can reuse its storage.
class Engine {
  Engine(String root, String name, String saved) {
    final library = DynamicLibrary.open(
      Platform.isAndroid
          ? 'libfossdrop_core.so'
          : p.join(
              p.dirname(Platform.resolvedExecutable),
              Platform.isWindows
                  ? 'fossdrop_core.dll'
                  : 'lib/libfossdrop_core.so',
            ),
    );
    final start = library.lookupFunction<_Start, _Start>('fd_start');
    _call = library.lookupFunction<_Call, _Call>('fd_call');
    _stop = library.lookupFunction<_Stop, void Function(Pointer<Void>)>(
      'fd_stop',
    );
    _engine = using(
      (arena) => start(
        root.toNativeUtf8(allocator: arena),
        name.toNativeUtf8(allocator: arena),
        saved.toNativeUtf8(allocator: arena),
      ),
    );
    if (_engine == nullptr) {
      throw StateError(
        'Cannot open the inbox, network listener or device identity.',
      );
    }
  }

  late Pointer<Void> _engine;
  late final _Call _call;
  late final void Function(Pointer<Void>) _stop;

  List<String> call(List<String> fields) {
    if (_engine == nullptr) throw StateError('Engine has stopped.');
    if (fields.any((f) => f.contains(RegExp(r'[\x00\r\n]')))) {
      throw const FormatException('Unsupported control character.');
    }
    final response = using(
      (arena) => _call(
        _engine,
        fields.join('\n').toNativeUtf8(allocator: arena),
      ).toDartString(),
    ).split('\n');
    if (response.removeAt(0) != 'ok') throw StateError(response.first);
    return response;
  }

  void close() {
    if (_engine != nullptr) _stop(_engine);
    _engine = nullptr;
  }
}
