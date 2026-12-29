// SPDX-License-Identifier: Apache-2.0
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

enum AppPalette {
  teal('Teal', Color(0xff006c61)),
  ocean('Ocean', Color(0xff005cb8)),
  indigo('Indigo', Color(0xff4546a4)),
  violet('Violet', Color(0xff7847aa)),
  rose('Rose', Color(0xffaa385b)),
  forest('Forest', Color(0xff386641)),
  amber('Amber', Color(0xff9c5900)),
  slate('Slate', Color(0xff566372));

  const AppPalette(this.label, this.seed);
  final String label;
  final Color seed;
}

class AppAppearance {
  const AppAppearance({
    this.mode = ThemeMode.system,
    this.palette = AppPalette.teal,
  });

  final ThemeMode mode;
  final AppPalette palette;
  static const _store = FlutterSecureStorage();
  static const _key = 'fossdrop.appearance.v1';

  static Future<AppAppearance> load() async {
    try {
      final parts = (await _store.read(key: _key))?.split(':') ?? [];
      if (parts.length == 2) {
        return AppAppearance(
          mode: ThemeMode.values.firstWhere(
            (mode) => mode.name == parts[0],
            orElse: () => ThemeMode.system,
          ),
          palette: AppPalette.values.firstWhere(
            (palette) => palette.name == parts[1],
            orElse: () => AppPalette.teal,
          ),
        );
      }
    } catch (_) {
      // The app can still start with its default appearance.
    }
    return const AppAppearance();
  }

  Future<void> save() =>
      _store.write(key: _key, value: '${mode.name}:${palette.name}');

  ThemeData theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: palette.seed,
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surfaceContainerLowest,
      inputDecorationTheme: const InputDecorationThemeData(
        border: OutlineInputBorder(),
      ),
    );
  }
}

class AppearancePage extends StatefulWidget {
  const AppearancePage(this.initial, this.onChanged, {super.key});

  final AppAppearance initial;
  final ValueChanged<AppAppearance> onChanged;

  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  late AppAppearance _appearance = widget.initial;
  bool _saving = false;

  Future<void> _set({ThemeMode? mode, AppPalette? palette}) async {
    final next = AppAppearance(
      mode: mode ?? _appearance.mode,
      palette: palette ?? _appearance.palette,
    );
    setState(() => _saving = true);
    try {
      await next.save();
      if (!mounted) return;
      _appearance = next;
      widget.onChanged(next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save appearance.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Appearance')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('Mode', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    // ChoiceChip's built-in check overlays the avatar. Swap
                    // the icon instead so both use the same space.
                    for (final (mode, label, icon) in const [
                      (
                        ThemeMode.system,
                        'System',
                        Icons.brightness_auto_outlined,
                      ),
                      (ThemeMode.light, 'Light', Icons.light_mode_outlined),
                      (ThemeMode.dark, 'Dark', Icons.dark_mode_outlined),
                    ])
                      ChoiceChip(
                        avatar: Icon(
                          _appearance.mode == mode ? Icons.check : icon,
                          size: 18,
                        ),
                        label: Text(label),
                        selected: _appearance.mode == mode,
                        showCheckmark: false,
                        onSelected: _saving
                            ? null
                            : (selected) {
                                if (selected) _set(mode: mode);
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                Text(
                  'Colour theme',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final palette in AppPalette.values)
                      ChoiceChip(
                        avatar: CircleAvatar(backgroundColor: palette.seed),
                        label: Text(palette.label),
                        selected: _appearance.palette == palette,
                        onSelected: _saving
                            ? null
                            : (selected) {
                                if (selected) _set(palette: palette);
                              },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
