// SPDX-License-Identifier: Apache-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:fossdrop/main.dart';

void main() {
  testWidgets('displays the configured name and build check', (tester) async {
    await tester.pumpWidget(const BuildCheck(name: 'Test Device'));
    expect(find.text('Test Device'), findsOneWidget);
    expect(find.text('Build check · 0.0.1'), findsOneWidget);
  });
}
