// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/files.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('content-');
  });
  tearDown(() => temp.delete(recursive: true));

  test('text limit counts UTF-8 bytes and keeps original whitespace', () async {
    final text = '🫖' * (maxTextBytes ~/ 4);
    await expectLater(Source.text(temp, '${text}x'), throwsFormatException);
    await expectLater(Source.text(temp, ' \n'), throwsFormatException);
    final draft = await Source.text(temp, text);
    expect(await draft.readText(), text);
    final other = await Source.text(temp, '  hi\n');
    await draft.discardDraft();
    expect(await File(draft.path).exists(), isFalse);
    expect(await other.readText(), '  hi\n');
  });

  test('preview checks image data and leaves originals alone', () async {
    final path = p.join(temp.path, 'photo.PNG');
    final source = Source.local(path);
    expect(source.kind, ContentKind.image);
    final file = await File(path).writeAsString('not a PNG');
    await expectLater(previewImage(path), throwsFormatException);
    final original = image.encodePng(image.Image(width: 1300, height: 130));
    await file.writeAsBytes(original);
    final thumb = image.decodePng(await previewImage(path))!;
    expect(thumb.width, 1024);
    await source.discardDraft();
    expect(await file.readAsBytes(), orderedEquals(original));
  });
}
