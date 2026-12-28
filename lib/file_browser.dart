// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'files.dart';
import 'image_preview.dart';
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
  static const _storage = (id: 'shared:primary', name: 'Internal storage');
  bool? _storageAccess;
  List<_Folder> _roots = [];
  final _trail = <_Folder>[];
  List<_Entry> _entries = [];
  bool _loading = true, _picking = false, _limited = false;
  String? _error;
  final _search = TextEditingController();
  final _favorites = <String>{};
  final _selected = <String>{};
  final _recents = <String>[];
  bool _showFavorites = false, _showRecent = false;
  bool _descending = false;
  bool _multiSelect = false;

  Future<void> _toggleFavorite(_Entry item) async {
    setState(() => _picking = true);
    try {
      final added = await platform.invokeMethod<bool>('toggleFavorite', {
        'tree': _trail.first.id,
        'id': item.id,
      });
      if (!mounted) return;
      if (added == true) {
        _favorites.add(item.id);
      } else {
        _favorites.remove(item.id);
      }
    } catch (_) {
      _error = 'Could not update favorites. Check folder access.';
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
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
        _storageAccess = await platform.invokeMethod<bool>('storageAccess');
        if (!mounted) return;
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
        _favorites
          ..clear()
          ..addAll((list?['favorites'] as List? ?? []).whereType<String>());
        _recents
          ..clear()
          ..addAll((list?['recents'] as List? ?? []).whereType<String>());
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
    _selected.clear();
    _search.clear();
    _showFavorites = false;
    _showRecent = false;
    if (folder == null) {
      _trail.removeLast();
    } else {
      _trail.add(folder);
    }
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
      Navigator.pop<List<Source>>(context, [
        source is Source
            ? source
            : Source.android(source as Map<Object?, Object?>),
      ]);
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

  Future<void> _chooseSelected() async {
    if (_selected.isEmpty) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final sources = <Source>[];
      for (final item in _entries.where(
        (item) => _selected.contains(item.id),
      )) {
        if (!mounted) return;
        final raw = await platform.invokeMapMethod<Object?, Object?>(
          'folderPick',
          {'tree': _trail.first.id, 'id': item.id},
        );
        if (raw == null)
          throw StateError('Selected file is no longer available');
        sources.add(Source.android(raw));
      }
      if (mounted) Navigator.pop<List<Source>>(context, sources);
    } catch (_) {
      if (mounted)
        setState(
          () => _error =
              'Could not read the selected files. Check access and free space.',
        );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _details(_Entry item) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.folder ? 'Folder' : 'File'),
            if (!item.folder)
              Text('Size: ${item.size < 0 ? 'Unknown' : fileSize(item.size)}'),
            Text('Location: ${_trail.map((e) => e.name).join(' / ')}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _preview(_Entry item) async {
    if (item.folder || _picking) return;
    final kind = kindOf(item.name);
    if (kind == ContentKind.file ||
        item.size >
            (kind == ContentKind.text ? maxTextBytes : maxPreviewImageBytes)) {
      setState(() => _error = 'Preview is unavailable for this file.');
      return;
    }
    File? temporary;
    setState(() => _picking = true);
    try {
      final raw = await platform.invokeMapMethod<Object?, Object?>(
        'folderPreview',
        {'tree': _trail.first.id, 'id': item.id},
      );
      if (raw == null) return;
      final source = Source.android(raw);
      if (raw['temporary'] == true) temporary = File(source.path);
      if (!mounted) return;
      if (source.kind == ContentKind.text) {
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
            ],
          ),
        );
      } else {
        await showImagePreview(context, source);
      }
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Preview is unavailable for this file.');
    } finally {
      try {
        await temporary?.delete();
      } on FileSystemException {
        // The Android cache may already have been reclaimed.
      }
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _browseStorage() async {
    setState(() => _picking = true);
    try {
      final allowed =
          await platform.invokeMethod<bool>('storageAccess') == true ||
          await platform.invokeMethod<bool>('storageSettings') == true;
      if (!mounted) return;
      _storageAccess = allowed;
      if (allowed) {
        _go(_storage);
      } else {
        _error = 'Internal storage access is off. You can still add a folder.';
      }
    } on PlatformException {
      _error = 'Could not open storage settings. Try Add location.';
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

  Future<void> _open(_Entry item) async {
    try {
      await platform.invokeMethod<void>('openEntry', {
        'tree': _trail.first.id,
        'id': item.id,
      });
    } on PlatformException {
      if (mounted)
        setState(() => _error = 'No Android app can open this file.');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final busy = _loading || _picking;
      final root = _trail.isEmpty;
      final items =
          _entries
              .where(
                (item) =>
                    item.folder ||
                    !widget.images ||
                    item.image ||
                    kindOf(item.name) == ContentKind.image,
              )
              .where(
                (item) => item.name.toLowerCase().contains(
                  _search.text.toLowerCase(),
                ),
              )
              .where((item) => !_showFavorites || _favorites.contains(item.id))
              .where((item) => !_showRecent || _recents.contains(item.id))
              .toList()
            ..sort((a, b) {
              if (_showRecent)
                return _recents.indexOf(a.id).compareTo(_recents.indexOf(b.id));
              final folder = a.folder == b.folder ? 0 : (a.folder ? -1 : 1);
              if (folder != 0) return folder;
              final order = a.name.toLowerCase().compareTo(
                b.name.toLowerCase(),
              );
              return _descending ? -order : order;
            });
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
              root ? (widget.images ? 'Images' : 'Files') : _trail.last.name,
            ),
            actions: [
              if (!root)
                IconButton(
                  tooltip: _showFavorites ? 'Show all files' : 'Show favorites',
                  icon: Icon(_showFavorites ? Icons.star : Icons.star_outline),
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          _showRecent = false;
                          _showFavorites = !_showFavorites;
                        }),
                ),
              if (!root)
                IconButton(
                  tooltip: _showRecent ? 'Show all files' : 'Show recent files',
                  icon: Icon(
                    _showRecent ? Icons.history_toggle_off : Icons.history,
                  ),
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          _showFavorites = false;
                          _showRecent = !_showRecent;
                        }),
                ),
              if (!root && !_showRecent)
                IconButton(
                  tooltip: _descending ? 'Sort ascending' : 'Sort descending',
                  icon: const Icon(Icons.sort_by_alpha),
                  onPressed: () => setState(() => _descending = !_descending),
                ),
              if (!root)
                IconButton(
                  tooltip: _multiSelect
                      ? 'Select one file'
                      : 'Select multiple files',
                  icon: Icon(
                    _multiSelect ? Icons.check_box : Icons.library_add_check,
                  ),
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          _multiSelect = !_multiSelect;
                          _selected.clear();
                        }),
                ),
            ],
          ),
          body: SafeArea(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (root) ...[
                        if (_storageAccess != null)
                          ListTile(
                            leading: const Icon(Icons.phone_android),
                            title: Text(_storage.name),
                            subtitle: Text(
                              _storageAccess == true
                                  ? 'Browse shared files on this phone.'
                                  : 'Allow all files access in Android settings, or add one folder below.',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: busy ? null : _browseStorage,
                          ),
                        ListTile(
                          leading: const Icon(Icons.folder_open),
                          title: const Text('Add location'),
                          subtitle: const Text(
                            'Choose a folder to browse inside FossDrop.',
                          ),
                          onTap: busy ? null : _grant,
                        ),
                        ListTile(
                          leading: const Icon(Icons.open_in_new),
                          title: const Text('Browse all files with Android'),
                          onTap: busy ? null : () => _choose(),
                        ),
                        if (_roots.isEmpty && _storageAccess == null)
                          const ListTile(
                            subtitle: Text(
                              'Add a location or browse with Android to start.',
                            ),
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
                      if (!root)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: TextField(
                            controller: _search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: 'Search this folder',
                              suffixIcon: IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _search.clear();
                                  setState(() {});
                                },
                              ),
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      if (_showRecent)
                        const ListTile(
                          title: Text('Recently picked in this folder'),
                        ),
                      if (_error case final error?)
                        ListTile(title: Text(error)),
                      if (busy) const LinearProgressIndicator(),
                      if (_limited)
                        const ListTile(
                          subtitle: Text(
                            'Showing up to 1,000 entries. Use Android’s picker for the full folder.',
                          ),
                        ),
                      if (_multiSelect && !root)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: FilledButton.icon(
                            onPressed: busy || _selected.isEmpty
                                ? null
                                : _chooseSelected,
                            icon: const Icon(Icons.send),
                            label: Text('Share ${_selected.length} selected'),
                          ),
                        ),
                      if (!busy && !root && items.isEmpty)
                        const ListTile(
                          subtitle: Text(
                            'This folder has no selectable files.',
                          ),
                        ),
                    ],
                  ),
                ),
                SliverList.builder(
                  itemCount: root ? 0 : items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final selected = _selected.contains(item.id);
                    return ListTile(
                      leading: item.folder
                          ? const Icon(Icons.folder_outlined)
                          : _multiSelect
                          ? Checkbox(
                              value: selected,
                              onChanged: busy
                                  ? null
                                  : (_) => setState(() {
                                      if (selected) {
                                        _selected.remove(item.id);
                                      } else {
                                        _selected.add(item.id);
                                      }
                                    }),
                            )
                          : const Icon(Icons.insert_drive_file_outlined),
                      title: Text(item.name),
                      subtitle: !item.folder && item.size >= 0
                          ? Text(fileSize(item.size))
                          : null,
                      onTap: busy
                          ? null
                          : item.folder
                          ? () => _go((id: item.id, name: item.name))
                          : _multiSelect
                          ? () => setState(() {
                              if (selected) {
                                _selected.remove(item.id);
                              } else {
                                _selected.add(item.id);
                              }
                            })
                          : () => _choose(item),
                      onLongPress: busy || item.folder
                          ? null
                          : () => _preview(item),
                      trailing: item.folder
                          ? null
                          : PopupMenuButton<String>(
                              enabled: !busy,
                              onSelected: (action) {
                                if (action == 'favorite')
                                  unawaited(_toggleFavorite(item));
                                if (action == 'details') _details(item);
                                if (action == 'preview') _preview(item);
                                if (action == 'open') _open(item);
                              },
                              itemBuilder: (context) => [
                                PopupMenuItem(
                                  value: 'favorite',
                                  child: Text(
                                    _favorites.contains(item.id)
                                        ? 'Remove favorite'
                                        : 'Add favorite',
                                  ),
                                ),
                                const PopupMenuItem(
                                  value: 'preview',
                                  child: Text('Preview'),
                                ),
                                const PopupMenuItem(
                                  value: 'open',
                                  child: Text('Open with…'),
                                ),
                                const PopupMenuItem(
                                  value: 'details',
                                  child: Text('Details'),
                                ),
                              ],
                            ),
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
