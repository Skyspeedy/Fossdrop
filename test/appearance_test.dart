// SPDX-License-Identifier: Apache-2.0
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/appearance.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('appearance applies a mode and palette and restores both', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    var initial = await AppAppearance.load();
    var current = initial;
    Future<void> showAppearance() => tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          themeMode: current.mode,
          theme: current.theme(Brightness.light),
          darkTheme: current.theme(Brightness.dark),
          home: AppearancePage(
            initial,
            (next) => setState(() => current = next),
          ),
        ),
      ),
    );
    ColorScheme colors() =>
        Theme.of(tester.element(find.text('Appearance'))).colorScheme;
    bool selected(String label) => tester
        .widget<ChoiceChip>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(ChoiceChip),
          ),
        )
        .selected;

    await showAppearance();
    expect(selected('System'), isTrue);
    expect(colors().brightness, Brightness.dark);
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(colors().brightness, Brightness.light);
    final teal = colors().primary;
    await tester.tap(find.text('Violet'));
    await tester.pumpAndSettle();
    expect(selected('Violet'), isTrue);
    final violet = colors().primary;
    expect(violet, isNot(teal));

    await tester.pumpWidget(const SizedBox.shrink());
    initial = current = await AppAppearance.load();
    await showAppearance();
    expect(selected('Light'), isTrue);
    expect(selected('Violet'), isTrue);
    expect(colors().primary, violet);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(colors().brightness, Brightness.dark);
    expect(selected('Violet'), isTrue);
  });
}
