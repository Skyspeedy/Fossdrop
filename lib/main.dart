// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'file_browser.dart';
import 'files.dart';
import 'image_preview.dart';
import 'optical_view.dart';
import 'pairing.dart';
import 'radios.dart';
import 'session.dart';
import 'update_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final name = (await rootBundle.loadString('app_name.txt')).trim();
  runApp(App(name: name, appearance: await AppAppearance.load()));
}

const contentIcons = {
  ContentKind.file: Icons.insert_drive_file_outlined,
  ContentKind.text: Icons.notes,
  ContentKind.image: Icons.image_outlined,
};
const heading = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);

class App extends StatefulWidget {
  const App({required this.name, required this.appearance, super.key});
  final String name;
  final AppAppearance appearance;
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  late AppAppearance _appearance = widget.appearance;
  Session? session;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    try {
      final model = await Session.open();
      if (mounted) {
        setState(() => session = model);
      } else {
        model.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  void _openAppearance(BuildContext context) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AppearancePage(_appearance, (value) {
          if (mounted) setState(() => _appearance = value);
        }),
      ),
    );
  }

  @override
  void dispose() {
    session?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: widget.name,
      debugShowCheckedModeBanner: false,
      theme: _appearance.theme(Brightness.light),
      darkTheme: _appearance.theme(Brightness.dark),
      themeMode: _appearance.mode,
      home: session != null
          ? Home(widget.name, session!, onAppearance: _openAppearance)
          : Scaffold(
              body: Center(
                child: failed
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Could not start sharing',
                              style: heading,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Check your system keyring, local network access and app files.',
                              textAlign: TextAlign.center,
                            ),
                            TextButton(
                              onPressed: () {
                                setState(() => failed = false);
                                start();
                              },
                              child: const Text('Try again'),
                            ),
                          ],
                        ),
                      )
                    : const CircularProgressIndicator(),
              ),
            ),
    );
  }
}

class Home extends StatefulWidget {
  const Home(this.title, this.model, {this.onAppearance, super.key});
  final String title;
  final Session model;
  final ValueChanged<BuildContext>? onAppearance;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Session get model => widget.model;
  ColorScheme get colors => Theme.of(context).colorScheme;
  bool dragging = false, picking = false, managing = false;
  bool _previewing = false;

  Future<void> _receiverSettings({required bool battery}) async {
    try {
      await const MethodChannel('org.fossdrop/background')
          .invokeMethod<void>('receiverSettings', {'battery': battery});
    } on PlatformException {
      if (mounted) model.notice('Could not open Android settings.');
    }
  }

  Future<void> pick({bool files = false}) async {
    setState(() => picking = true);
    try {
      final kind = files
          ? ContentKind.file
          : await showDialog<ContentKind>(
              context: context,
              builder: (context) => SimpleDialog(
                title: const Text('What would you like to send?'),
                children: [
                  for (final entry in const {
                    ContentKind.file: 'File',
                    ContentKind.image: 'Image',
                    ContentKind.text: 'Text',
                  }.entries)
                    ListTile(
                      leading: Icon(
                        contentIcons[entry.key],
                        color: colors.primary,
                      ),
                      title: Text(entry.value),
                      onTap: () => Navigator.pop(context, entry.key),
                    ),
                ],
              ),
            );
      if (!mounted || kind == null) return;
      if (kind == ContentKind.text) {
        final form = GlobalKey<FormState>();
        var value = '';
        final text = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Send text'),
            scrollable: true,
            content: Form(
              key: form,
              child: TextFormField(
                autofocus: true,
                minLines: 3,
                maxLines: 8,
                decoration: const InputDecoration(
                  hintText: 'Type or paste text',
                ),
                onChanged: (input) => value = input,
                validator: textError,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if (form.currentState!.validate())
                    Navigator.pop(context, value);
                },
                child: const Text('Choose device'),
              ),
            ],
          ),
        );
        if (mounted && text != null) await model.selectText(text);
        return;
      }
      final images = kind == ContentKind.image;
      final sources = Platform.isAndroid
          ? await Navigator.push<List<Source>>(
              context,
              MaterialPageRoute(
                builder: (_) => FileBrowser(model, images: images),
              ),
            )
          : [if (await chooseFile(images: images) case final source?) source];
      if (mounted && sources != null && sources.isNotEmpty) {
        if (sources.length == 1) {
          model.select(sources.single);
        } else {
          model.selectMany(sources);
        }
      }
    } catch (_) {
      if (mounted)
        model.notice('Could not read the file. Check access and free space.');
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> preview(Source source) async {
    if (_previewing) return;
    _previewing = true;
    try {
      if (source.kind == ContentKind.image) {
        await showImagePreview(context, source);
        return;
      }
      final text = await source.readText();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(source.name),
          scrollable: true,
          content: SelectableText(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) Navigator.pop(context);
                if (mounted) model.notice('Text copied');
              },
              child: const Text('Copy text'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted)
        model.notice('Preview supports small UTF-8 text, JPEG and PNG files.');
    } finally {
      _previewing = false;
    }
  }

  Future<void> save(Source source) async {
    try {
      if (await exportFile(source) && mounted)
        model.notice('Saved ${source.name}');
    } catch (_) {
      if (mounted) model.notice('Could not save a copy. Try another location.');
    }
  }

  Future<void> clear() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear recently received?'),
        content: const Text(
          'This deletes the copies stored in the app. Files you saved elsewhere are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await model.clearRecent();
  }

  Future<void> settings(Peer peer) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(peer.name),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Key ${peer.pin.substring(0, 12)}',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
          for (final choice in {
            'ask': 'Ask first',
            'auto': 'Auto-accept',
            'ip': 'Connect by IP address',
            'forget': 'Remove device',
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, choice.key),
              child: Row(
                children: [
                  Icon(
                    choice.key == (peer.auto ? 'auto' : 'ask')
                        ? Icons.check_circle
                        : switch (choice.key) {
                            'forget' => Icons.link_off,
                            'ip' => Icons.lan_outlined,
                            _ => Icons.circle_outlined,
                          },
                    color: choice.key == 'forget'
                        ? colors.error
                        : colors.primary,
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(choice.value)),
                ],
              ),
            ),
        ],
      ),
    );
    if (!mounted || !model.peers.containsKey(peer.pin)) return;
    switch (action) {
      case 'ask':
      case 'auto':
        model.policy(peer, action == 'auto');
      case 'ip':
        final route = await addressDialog(context, peer);
        if (route != null && mounted) model.route(route);
      case 'forget':
        model.remove(peer);
    }
  }

  Future<void> optical({Source? source}) async {
    if (!model.opticalEnabled) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            source == null ? OpticalScan(model) : OpticalSend(model, source),
      ),
    );
  }

  Widget peerRow(Peer peer, bool online, Source? selected) {
    final manual = model.discovery.manual.containsKey(peer.pin);
    final bluetooth = model.discovery.bluetooth[peer.pin];
    final viaBle =
        bluetooth != null && model.discovery.nearby[peer.pin] == bluetooth;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      leading: CircleAvatar(
        radius: 24,
        backgroundColor: online
            ? colors.primaryContainer
            : colors.surfaceContainer,
        child: Icon(
          peer.name.startsWith('Android') ? Icons.smartphone : Icons.laptop,
          color: online ? colors.onPrimaryContainer : colors.onSurfaceVariant,
        ),
      ),
      title: Text(
        peer.name,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        '${manual
            ? 'Manual IP'
            : online
            ? (viaBle ? 'BLE · LAN' : 'Nearby')
            : 'Offline'} · ${peer.auto ? 'Auto-accept' : 'Ask first'}',
      ),
      onTap: selected != null && online
          ? () => model.sharingBatch.isNotEmpty
                ? model.sendMany(peer.pin)
                : model.send(peer.pin, selected)
          : () => settings(peer),
      trailing: selected != null && online
          ? FilledButton(
              onPressed: () => model.sharingBatch.isNotEmpty
                  ? model.sendMany(peer.pin)
                  : model.send(peer.pin, selected),
              child: Text(
                model.sharingBatch.isEmpty
                    ? 'Send'
                    : 'Send ${model.sharingBatch.length}',
              ),
            )
          : IconButton(
              tooltip: 'Device settings',
              onPressed: () => settings(peer),
              icon: const Icon(Icons.more_horiz),
            ),
    );
  }

  Widget devices() {
    final routes = model.discovery.nearby;
    final nearby = model.peers.values.where((p) => routes.containsKey(p.pin));
    final offline = model.peers.values.where((p) => !routes.containsKey(p.pin));
    final source = model.sharing;
    final batch = model.sharingBatch;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  source == null && batch.isEmpty
                      ? 'Nearby devices'
                      : 'Choose a device',
                  style: heading,
                ),
              ),
              IconButton(
                tooltip: 'Refresh discovery',
                onPressed: model.discovery.refreshing
                    ? null
                    : model.discovery.refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (source != null || batch.isNotEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(
                    source == null
                        ? Icons.library_books
                        : contentIcons[source.kind],
                    color: colors.onPrimaryContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      source?.name ?? '${batch.length} files selected',
                      style: TextStyle(color: colors.onPrimaryContainer),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (source != null && source.kind != ContentKind.file)
                    IconButton(
                      tooltip: 'Preview selection',
                      color: colors.onPrimaryContainer,
                      onPressed: () => preview(source),
                      icon: const Icon(Icons.visibility_outlined),
                    ),
                  IconButton(
                    tooltip: 'Remove selection',
                    color: colors.onPrimaryContainer,
                    onPressed: () => model.select(null),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          if (source != null && batch.isEmpty && model.opticalEnabled)
            OutlinedButton.icon(
              onPressed: () => optical(source: source),
              icon: const Icon(Icons.qr_code),
              label: const Text('Send directly by QR'),
            ),
          if (nearby.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 22),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 34,
                    backgroundColor: colors.primaryContainer,
                    child: Icon(
                      Icons.devices_rounded,
                      size: 34,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    model.peers.isEmpty
                        ? 'Pair your first device'
                        : 'No paired devices nearby',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    model.discovery.active
                        ? 'Open ${widget.title} on both devices and connect them to the same network.'
                        : 'Refresh discovery or connect using the other device’s IP address and port.',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      height: 1.45,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          for (final peer in nearby)
            peerRow(peer, true, source ?? batch.firstOrNull),
          if (offline.isNotEmpty) ...[
            TextButton.icon(
              onPressed: () => setState(() => managing = !managing),
              icon: Icon(managing ? Icons.expand_less : Icons.expand_more),
              label: Text('Offline devices (${offline.length})'),
            ),
            if (managing)
              for (final peer in offline)
                peerRow(peer, false, source ?? batch.firstOrNull),
          ],
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => model.showPairing(true),
            icon: const Icon(Icons.add_link),
            label: const Text('Pair device'),
          ),
          if (model.peers.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                final peer = await showDialog<Peer>(
                  context: context,
                  builder: (context) => SimpleDialog(
                    title: const Text('Connect by IP address'),
                    children: [
                      for (final item in model.peers.values)
                        SimpleDialogOption(
                          onPressed: () => Navigator.pop(context, item),
                          child: Text(item.name),
                        ),
                    ],
                  ),
                );
                if (mounted && peer != null) {
                  final endpoint = await addressDialog(context, peer);
                  if (mounted && endpoint != null) model.route(endpoint);
                }
              },
              icon: const Icon(Icons.lan_outlined, size: 18),
              label: const Text('Connect by IP address'),
            ),
        ],
      ),
    );
  }

  Widget recent() => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Recently received', style: heading)),
            TextButton(
              onPressed: model.inbox.isEmpty ? null : clear,
              child: const Text('Clear'),
            ),
          ],
        ),
        if (model.inbox.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
              'Files, images and text you receive will appear here.',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
        for (final item in model.inbox)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              contentIcons[item.source.kind],
              color: colors.primary,
            ),
            onTap: item.source.kind == ContentKind.file
                ? null
                : () => preview(item.source),
            title: Text(
              item.source.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              item.source.kind == ContentKind.file
                  ? fileSize(item.size)
                  : '${fileSize(item.size)} · Preview',
            ),
            trailing: IconButton(
              tooltip: 'Save a copy',
              icon: const Icon(Icons.save_alt),
              onPressed: () => save(item.source),
            ),
          ),
      ],
    ),
  );

  Widget transfer(Transfer row) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              row.sending ? Icons.north_east : Icons.south_west,
              color: colors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                row.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (row.active)
              TextButton(
                onPressed: () => model.cancel(row.job),
                child: const Text('Cancel'),
              )
            else ...[
              if (row.sending)
                TextButton(
                  onPressed: () => model.dismiss(row.job, resume: true),
                  child: const Text('Resume'),
                ),
              IconButton(
                tooltip: 'Dismiss',
                onPressed: () => model.dismiss(row.job),
                icon: const Icon(Icons.close),
              ),
            ],
          ],
        ),
        if (row.active)
          LinearProgressIndicator(
            value: row.size == 0 ? null : row.done / row.size,
          ),
        const SizedBox(height: 6),
        Text(
          [
            if (row.resumed) 'Resumed',
            row.status,
            if (row.size > 0) '${fileSize(row.done)} / ${fileSize(row.size)}',
          ].join(' · '),
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
      ],
    ),
  );

  Widget radioOptions(Radios radios) {
    final addresses = {
      if (radios.groupIp != null) radios.groupIp!,
      for (final address in model.discovery.addresses) address.split(':').first,
    };
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
      title: const Text('Nearby radios · Experimental'),
      subtitle: Text(
        [
          if (radios.ble) 'Bluetooth active',
          if (radios.direct) 'Wi-Fi Direct active',
          if (!radios.ble && !radios.direct) 'Off',
        ].join(' · '),
      ),
      children: [
        const Text(
          'Bluetooth: find paired devices on the same network. Advertise a local address and short key ID for two minutes.',
        ),
        if (radios.ble)
          TextButton(
            onPressed: radios.busy ? null : () => radios.command('stopBle'),
            child: const Text('Stop Bluetooth discovery'),
          )
        else if (addresses.isEmpty)
          const Text('Connect to a network and refresh discovery first.')
        else
          for (final ip in addresses)
            TextButton.icon(
              onPressed: radios.busy ? null : () => radios.command('ble', ip),
              icon: const Icon(Icons.bluetooth),
              label: Text('Discover via BLE · $ip'),
            ),
        const Divider(),
        const Text(
          'Wi-Fi Direct: search on both phones, select the other phone on one, then approve Android’s prompt. Pairing is a separate step.',
        ),
        if (radios.status.isNotEmpty) Text(radios.status),
        if (radios.groupIp != null)
          SelectableText(
            'This device · ${radios.groupIp}:${model.discovery.port}',
          ),
        for (final peer in radios.peers.entries)
          ListTile(
            title: Text(
              peer.value.replaceAll(
                RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'),
                '',
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(peer.key),
            trailing: const Icon(Icons.wifi),
            onTap: radios.busy
                ? null
                : () => radios.command('connect', peer.key),
          ),
        if (radios.groupIp == null)
          TextButton(
            onPressed: radios.busy ? null : () => radios.command('direct'),
            child: const Text('Find Wi-Fi Direct devices'),
          ),
        if (radios.direct)
          TextButton(
            onPressed: radios.busy ? null : () => radios.command('stopDirect'),
            child: const Text('Stop Wi-Fi Direct'),
          ),
      ],
    );
  }

  Widget body() {
    final discovery = model.discovery;
    final choosing = model.sharing != null || model.sharingBatch.isNotEmpty;
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      children: [
        Row(
          children: [
            Icon(Icons.water_drop_rounded, size: 32, color: colors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.title,
                style: const TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (model.pairing)
              IconButton(
                tooltip: 'Close pairing',
                onPressed: () => model.showPairing(false),
                icon: const Icon(Icons.close),
              )
            else ...[
              if (widget.onAppearance case final open?)
                Semantics(
                  identifier: 'appearance-settings',
                  child: IconButton(
                    tooltip: 'Appearance',
                    onPressed: () => open(context),
                    icon: const Icon(Icons.palette_outlined),
                  ),
                ),
              FilledButton.icon(
                onPressed: picking ? null : pick,
                icon: const Icon(Icons.arrow_upward_rounded),
                label: Text(picking ? 'Choosing…' : 'Send'),
                style: FilledButton.styleFrom(minimumSize: const Size(108, 48)),
              ),
            ],
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Icon(
              discovery.active ? Icons.wifi : Icons.wifi_off,
              color: colors.onSurfaceVariant,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'This device · ${model.name}',
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (Platform.isAndroid && !model.pairing)
              OutlinedButton.icon(
                onPressed: picking ? null : () => pick(files: true),
                icon: const Icon(Icons.folder_open),
                label: const Text('Files'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(108, 48),
                ),
              ),
          ],
        ),
        const SizedBox(height: 5),
        SelectableText(
          discovery.addresses.isEmpty
              ? 'Listening on port ${discovery.port}'
              : discovery.addresses.join('   '),
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 16),
        if (model.message != null)
          Container(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.only(left: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    model.message!,
                    style: TextStyle(color: colors.onPrimaryContainer),
                  ),
                ),
                IconButton(
                  tooltip: 'Dismiss',
                  color: colors.onPrimaryContainer,
                  onPressed: () => model.notice(null),
                  icon: const Icon(Icons.close, size: 19),
                ),
              ],
            ),
          ),
        if (model.pairing)
          Panel(child: Pairing(model))
        else ...[
          if (choosing) devices(),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('Background receiving'),
            subtitle: Text(
              Platform.isAndroid
                  ? 'Keep listening for files while FossDrop is in the background.'
                  : 'Close to the system tray. Choose Quit there to stop.',
            ),
            value: model.background.enabled,
            onChanged: model.background.busy
                ? null
                : model.background.setEnabled,
          ),
          if (Platform.isAndroid && model.background.enabled)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => _receiverSettings(battery: false),
                    child: const Text('Ongoing notification'),
                  ),
                  TextButton(
                    onPressed: () => _receiverSettings(battery: true),
                    child: const Text('Unrestricted battery'),
                  ),
                ],
              ),
            ),
          if (model.radios case final radios?) radioOptions(radios),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('Auto-accept shared text'),
            subtitle: const Text(
              'Receive plain text from paired devices without an approval prompt.',
            ),
            value: model.autoAcceptText,
            onChanged: model.setAutoAcceptText,
          ),
          if (Platform.isAndroid)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(Icons.system_update),
              title: const Text('App updates'),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const UpdatePage()),
              ),
            ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('Optical file transfer · Experimental'),
            subtitle: const Text(
              'Direct screen-to-camera transfer; no pairing or network. Up to 128 KiB.',
            ),
            value: model.opticalEnabled,
            onChanged: model.enableOptical,
          ),
          if (model.opticalEnabled && Platform.isAndroid)
            OutlinedButton.icon(
              onPressed: optical,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Receive by QR'),
            ),
          const SizedBox(height: 12),
          for (final row in model.transfers.values) transfer(row),
          if (model.pendingBatchCount > 0)
            ListTile(
              title: Text(
                '${model.pendingBatchCount} more files in this batch',
              ),
              trailing: TextButton(
                onPressed: model.cancelPendingBatch,
                child: const Text('Cancel remaining'),
              ),
            ),
          if (choosing)
            recent()
          else
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 760)
                  return Column(children: [devices(), recent()]);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: devices()),
                    const SizedBox(width: 16),
                    Expanded(child: recent()),
                  ],
                );
              },
            ),
          if (!Platform.isAndroid)
            Text(
              'Drop a file here to choose a device.',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final request = model.requests.values.firstOrNull;
      Widget page = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: model.pairing ? 560 : 1040),
          child: body(),
        ),
      );
      if (!Platform.isAndroid) {
        page = DropTarget(
          enable: request == null && !model.pairing,
          onDragEntered: (_) => setState(() => dragging = true),
          onDragExited: (_) => setState(() => dragging = false),
          onDragDone: (details) {
            setState(() => dragging = false);
            if (details.files.length != 1) {
              model.notice('Drop one file at a time.');
              return;
            }
            model.select(Source.local(details.files.single.path));
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              page,
              if (dragging)
                ColoredBox(
                  color: colors.primaryContainer,
                  child: Center(
                    child: Text(
                      'Drop to share',
                      style: heading.copyWith(color: colors.onPrimaryContainer),
                    ),
                  ),
                ),
            ],
          ),
        );
      }
      return PopScope(
        canPop:
            request == null &&
            !model.pairing &&
            model.sharing == null &&
            model.sharingBatch.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || request != null) return;
          if (model.pairing) {
            model.showPairing(false);
          } else {
            model.select(null);
          }
        },
        child: Scaffold(
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                page,
                if (request != null) ...[
                  ModalBarrier(
                    dismissible: false,
                    color: colors.scrim.withValues(alpha: 0.48),
                  ),
                  Center(
                    child: RequestPopup(
                      request: request,
                      sender: model.peers[request.pin]?.name ?? request.label,
                      respond: (yes) => model.reply(request, yes),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class Panel extends StatelessWidget {
  const Panel({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Material(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Padding(padding: const EdgeInsets.all(18), child: child),
    ),
  );
}

class RequestPopup extends StatelessWidget {
  const RequestPopup({
    required this.request,
    required this.sender,
    required this.respond,
    super.key,
  });
  final Request request;
  final String sender;
  final ValueChanged<bool> respond;
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    icon: Icon(
      request.pairing
          ? Icons.verified_user_outlined
          : Icons.file_download_outlined,
      size: 36,
      color: Theme.of(context).colorScheme.primary,
    ),
    title: Text(
      request.pairing
          ? 'Pair with $sender?'
          : switch (kindOf(request.label)) {
              ContentKind.text => 'Text from $sender',
              ContentKind.image => 'Image from $sender',
              ContentKind.file => 'File from $sender',
            },
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (request.pairing) ...[
          const Text(
            'Confirm only if both devices show the same value.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 18),
          Text(
            groupCode(request.detail),
            style: const TextStyle(
              fontFamily: 'monospace',
              fontWeight: FontWeight.bold,
              fontSize: 26,
            ),
          ),
        ] else ...[
          Text(
            request.label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(request.detail),
        ],
      ],
    ),
    actions: [
      TextButton(onPressed: () => respond(false), child: const Text('Decline')),
      FilledButton(
        onPressed: () => respond(true),
        child: Text(request.pairing ? 'Confirm' : 'Accept'),
      ),
    ],
  );
}
