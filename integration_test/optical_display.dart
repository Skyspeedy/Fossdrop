// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fossdrop/optical.dart';
import 'package:fossdrop/optical_view.dart';

// Read only the pixels painted by OpticalSend. Doubling the logical size
// gives every module a whole number of 2 × 2 chroma samples in YUV 4:2:0.
Future<List<String>> _readDisplay(
  RenderRepaintBoundary box,
  bool colour,
) async {
  final image = await box.toImage(pixelRatio: 2);
  try {
    final data = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
    final width = image.width, height = image.height;
    final luma = Uint8List(width * height);
    final stride = (width + 1) ~/ 2;
    final cb = Uint8List(stride * ((height + 1) ~/ 2));
    final cr = Uint8List(cb.length);
    for (var i = 0; i < luma.length; i++) {
      final r = data.getUint8(4 * i);
      final g = data.getUint8(4 * i + 1);
      final b = data.getUint8(4 * i + 2);
      luma[i] = 16 + ((66 * r + 129 * g + 25 * b + 128) >> 8);
      if (!colour) continue;
      final x = i % width, y = i ~/ width;
      if (x.isEven && y.isEven) {
        final at = (y ~/ 2) * stride + x ~/ 2;
        cb[at] = 128 + ((-38 * r - 74 * g + 112 * b + 128) >> 8);
        cr[at] = 128 + ((112 * r - 94 * g - 18 * b + 128) >> 8);
      }
    }
    return await readOpticalFrame(width, height, [
      (bytes: luma, row: width, pixel: 1),
      if (colour) ...[
        (bytes: cb, row: stride, pixel: 1),
        (bytes: cr, row: stride, pixel: 1),
      ],
    ], colour);
  } finally {
    image.dispose();
  }
}

Future<OpticalFile> readDisplayedFile(WidgetTester tester, bool colour) async {
  final display = find.byType(OpticalSend);
  expect(display, findsOneWidget);
  final boundary = find.descendant(
    of: display,
    matching: find.byWidgetPredicate(
      (widget) => widget is RepaintBoundary && widget.child is AspectRatio,
    ),
  );
  // The caption below the square can start outside the ListView's viewport.
  // Approach the QR from the top on entry, or from Resume display on return.
  await tester.dragUntilVisible(
    boundary,
    find.descendant(of: display, matching: find.byType(ListView)),
    Offset(0, colour ? 160 : -160),
  );
  final painted = find.descendant(
    of: boundary,
    matching: find.byType(CustomPaint),
  );
  final collector = OpticalCollector();
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 15)) {
    // The display loops. A slow capture can miss a block or see a duplicate.
    await tester.pump(const Duration(milliseconds: 75));
    if (painted.evaluate().isEmpty) continue;
    expect(find.textContaining('Looping blocks'), findsOneWidget);
    final box = tester.renderObject<RenderRepaintBoundary>(boundary);
    final packets = await _readDisplay(box, colour);
    expect(packets, hasLength(colour ? 3 : 1));
    for (final packet in packets) {
      if (collector.add(packet)) {
        expect(collector.total, 3);
        return collector.open();
      }
    }
  }
  final labels = find.descendant(of: display, matching: find.byType(Text));
  fail(
    'File QR: read ${collector.done} of 3 blocks, multicolour=$colour, '
    '${tester.binding.lifecycleState}, '
    'visible: ${tester.widgetList<Text>(labels).map((text) => text.data)}',
  );
}
