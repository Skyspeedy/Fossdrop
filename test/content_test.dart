// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/files.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    final thumb = await previewImage(path);
    try {
      expect((thumb.width, thumb.height), (1024, 102));
    } finally {
      thumb.dispose();
    }
    await source.discardDraft();
    expect(await file.readAsBytes(), orderedEquals(original));
  });

  test(
    'JPEG preview fits the thumbnail and preserves portrait orientation',
    () async {
      final file = File(p.join(temp.path, 'portrait.jpg'));
      await file.writeAsBytes(
        image.encodeJpg(image.Image(width: 350, height: 1400)),
      );
      final thumb = await previewImage(file.path);
      try {
        expect((thumb.width, thumb.height), (256, 1024));
      } finally {
        thumb.dispose();
      }
    },
  );

  test('preview rejects a PNG over the decode budget', () async {
    final file = File(p.join(temp.path, 'large.png'));
    await file.writeAsBytes(
      image.encodePng(image.Image(width: 3000, height: 3000, numChannels: 1)),
    );
    await expectLater(previewImage(file.path), throwsFormatException);
  });
}
