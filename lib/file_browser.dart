// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'files.dart';
import 'session.dart';

class FileBrowser extends StatefulWidget {
  const FileBrowser(this.session, {required this.images, super.key});
  final Session session;
  final bool images;

  @override
  State<FileBrowser> createState() => _FileBrowserState();
}

typedef _Folder = ({String id, String name});
typedef _Entry = ({String id, String name, bool folder, bool image, int size});

class _FileBrowserState extends State<FileBrowser> {
  List<_Folder> _roots = [];
  final _trail = <_Folder>[];
  List<_Entry> _entries = [];
  bool _loading = true, _picking = false, _limited = false;
  String _search = '';
  String? _error;
  final _filter = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _entries = [];
      _limited = false;
    });
    try {
      if (_trail.isEmpty) {
        final roots =
            await platform.invokeListMethod<Map<Object?, Object?>>('folders') ??
            [];
        if (!mounted) return;
        _roots = [
          for (final root in roots)
            (id: root['uri'] as String, name: root['name'] as String),
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      } else {
        final list = await platform.invokeMapMethod<Object?, Object?>(
          'folderEntries',
          {
            'tree': _trail.first.id,
            if (_trail.length > 1) 'id': _trail.last.id,
          },
        );
        if (!mounted) return;
        _limited = list?['limited'] == true;
        _entries =
            [
              for (final Map<Object?, Object?> row
                  in (list?['entries'] as List? ?? []))
                (
                  id: row['id'] as String,
                  name: row['name'] as String,
                  folder: row['folder'] == true,
                  image: row['image'] == true,
                  size: row['size'] as int,
                ),
            ]..sort(
              (a, b) => a.folder == b.folder
                  ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
                  : a.folder
                  ? -1
                  : 1,
            );
      }
    } catch (_) {
      _error = 'Could not list this location. Check folder access or use Android’s picker.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _go(_Folder? folder) {
    if (folder == null) {
      _trail.removeLast();
    } else {
      _trail.add(folder);
    }
    _filter.clear();
    _search = '';
    unawaited(_load());
  }

  Future<void> _choose([_Entry? entry]) async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final source = entry == null
          ? await chooseFile(images: widget.images)
          : (await platform.invokeMapMethod<Object?, Object?>('folderPick', {
              'tree': _trail.first.id,
              'id': entry.id,
            }));
      if (!mounted || source == null) return;
      Navigator.pop(
        context,
        source is Source
            ? source
            : Source.android(source as Map<Object?, Object?>),
      );
    } catch (_) {
      if (mounted)
        setState(
          () =>
              _error = 'Could not read the file. Check access and free space.',
        );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _grant() async {
    setState(() => _picking = true);
    try {
      final uri = await platform.invokeMethod<String>('openFolder');
      if (uri != null && mounted) await _load();
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Could not add this folder. Try another local folder.',
        );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _forget(_Folder folder) async {
    setState(() => _picking = true);
    try {
      await platform.invokeMethod<void>('forgetFolder', {'tree': folder.id});
      if (mounted) await _load();
    } on PlatformException {
      if (mounted) setState(() => _error = 'Could not remove folder access.');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final busy = _loading || _picking;
      final root = _trail.isEmpty;
      final items = _entries
          .where(
            (item) =>
                (item.folder ||
                    !widget.images ||
                    item.image ||
                    kindOf(item.name) == ContentKind.image) &&
                item.name.toLowerCase().contains(_search),
          )
          .toList();
      final received = root
          ? widget.session.inbox
                .where(
                  (item) =>
                      (!widget.images ||
                          item.source.kind == ContentKind.image) &&
                      item.source.name.toLowerCase().contains(_search),
                )
                .toList()
          : <Received>[];
      return PopScope(
        canPop: root && !_picking,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !root && !busy) _go(null);
        },
        child: Scaffold(
          appBar: AppBar(
            leading: root
                ? null
                : BackButton(onPressed: busy ? null : () => _go(null)),
            title: Text(
              root
                  ? (widget.images ? 'Choose an image' : 'Choose a file')
                  : _trail.last.name,
            ),
          ),
          body: SafeArea(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (root) ...[
                        ListTile(
                          leading: const Icon(Icons.folder_open),
                          title: const Text('Add a local folder'),
                          subtitle: const Text(
                            'Grant access once, then browse here.',
                          ),
                          onTap: busy ? null : _grant,
                        ),
                        ListTile(
                          leading: const Icon(Icons.open_in_new),
                          title: const Text('Browse with Android'),
                          onTap: busy ? null : () => _choose(),
                        ),
                        for (final folder in _roots)
                          ListTile(
                            leading: const Icon(Icons.folder_outlined),
                            title: Text(folder.name),
                            onTap: busy ? null : () => _go(folder),
                            trailing: IconButton(
                              tooltip: 'Remove folder access',
                              onPressed: busy ? null : () => _forget(folder),
                              icon: const Icon(Icons.link_off),
                            ),
                          ),
                      ],
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: TextField(
                          controller: _filter,
                          decoration: InputDecoration(
                            labelText: root
                                ? 'Filter received files'
                                : 'Filter this folder',
                          ),
                          onChanged: (value) => setState(
                            () => _search = value.trim().toLowerCase(),
                          ),
                        ),
                      ),
                      if (_error case final error?)
                        ListTile(title: Text(error)),
                      if (busy) const LinearProgressIndicator(),
                      if (root)
                        const ListTile(title: Text('Recently received')),
                      if (_limited)
                        const ListTile(
                          subtitle: Text(
                            'Showing up to 1,000 entries. Use Android’s picker for the full folder.',
                          ),
                        ),
                      if (!busy && (root ? received.isEmpty : items.isEmpty))
                        const ListTile(subtitle: Text('No matching files.')),
                    ],
                  ),
                ),
                SliverList.builder(
                  itemCount: root ? received.length : items.length,
                  itemBuilder: (context, index) {
                    if (root) {
                      final item = received[index];
                      return ListTile(
                        leading: const Icon(Icons.insert_drive_file_outlined),
                        title: Text(item.source.name),
                        subtitle: Text(fileSize(item.size)),
                        onTap: busy
                            ? null
                            : () => Navigator.pop(context, item.source),
                      );
                    }
                    final item = items[index];
                    return ListTile(
                      leading: Icon(
                        item.folder
                            ? Icons.folder_outlined
                            : Icons.insert_drive_file_outlined,
                      ),
                      title: Text(item.name),
                      subtitle: !item.folder && item.size >= 0
                          ? Text(fileSize(item.size))
                          : null,
                      onTap: busy
                          ? null
                          : item.folder
                          ? () => _go((id: item.id, name: item.name))
                          : () => _choose(item),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
