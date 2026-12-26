// SPDX-License-Identifier: Apache-2.0
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final name = (await rootBundle.loadString('app_name.txt')).trim();
  runApp(BuildCheck(name: name));
}

class BuildCheck extends StatelessWidget {
  const BuildCheck({required this.name, super.key});
  final String name;

  @override
  Widget build(BuildContext context) {
    const teal = Color(0xff006c61);
    return MaterialApp(
      title: name,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: teal, useMaterial3: true),
      home: Scaffold(
        backgroundColor: const Color(0xfff6f8f9),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.water_drop_rounded, size: 76, color: teal),
              const SizedBox(height: 12),
              Text(
                name,
                style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Build check · 0.0.1',
                style: TextStyle(color: Color(0xff475c60)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
