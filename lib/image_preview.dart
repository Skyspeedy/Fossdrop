// SPDX-License-Identifier: Apache-2.0
import 'package:material_ui/material_ui.dart';

import 'files.dart';

bool _previewing = false;

Future<void> showImagePreview(BuildContext context, Source source) async {
  if (_previewing) return;
  _previewing = true;
  try {
    final thumbnail = await previewImage(source.path);
    try {
      if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      final route = DialogRoute<void>(
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        builder: (context) => AlertDialog(
          title: Text(source.name),
          content: RawImage(image: thumbnail, fit: BoxFit.contain),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      await navigator.push(route);
      await route.completed;
    } finally {
      thumbnail.dispose();
    }
  } finally {
    _previewing = false;
  }
}
