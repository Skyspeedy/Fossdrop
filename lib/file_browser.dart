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
typedef _Entry = ({
  String tree,
  String id,
  String name,
  String? location,
  bool folder,
  bool image,
  int size,
  int? modified,
});
typedef _EntryKey = ({String tree, String id});
typedef _Origin = ({String tree, String? parent, _Entry item});

enum _FileSort {
  nameAscending('Name: A–Z'),
  nameDescending('Name: Z–A'),
  newest('Newest first'),
  oldest('Oldest first'),
  smallest('Smallest first'),
  largest('Largest first');

  const _FileSort(this.label);
  final String label;
}

class _FileBrowserState extends State<FileBrowser>
    with SingleTickerProviderStateMixin {
  static const _storage = (id: 'shared:primary', name: 'Internal storage');
  bool? _storageAccess;
  List<_Folder> _roots = [];
  final _trail = <_Folder>[];
  List<_Entry> _entries = [];
  bool _loading = true, _picking = false, _limited = false;
  String? _error;
  final _search = TextEditingController();
  late final _tabs = TabController(length: 2, vsync: this);
  final _favorites = <String>{};
  final _selected = <_EntryKey>{};
  final _recents = <String>[];
  bool _showFavorites = false, _showRecent = false;
  bool _recentTab = false;
  _FileSort _sort = _FileSort.nameAscending;
  bool _multiSelect = false;
  bool _writable = false;
  ({String action, _Origin origin})? _pending;
  String? get _directory => _trail.length > 1 ? _trail.last.id : null;
  _Origin _origin(_Entry item) =>
      (tree: item.tree, parent: _directory, item: item);
  _EntryKey _key(_Entry item) => (tree: item.tree, id: item.id);
  bool _isImage(_Entry item) =>
      !item.folder && (item.image || kindOf(item.name) == ContentKind.image);

  _Entry _entry(Map<Object?, Object?> row, String tree) => (
    tree: tree,
    id: row['id'] as String,
    name: row['name'] as String,
    location: row['location'] as String?,
    folder: row['folder'] == true,
    image: row['image'] == true,
    size: row['size'] as int,
    modified: row['modified'] as int?,
  );

  Future<void> _toggleFavorite(_Entry item) async {
    setState(() => _picking = true);
    try {
      final added = await platform.invokeMethod<bool>('toggleFavorite', {
        'tree': item.tree,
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
    _tabs.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load(restoreSort: true));
  }

  Future<void> _load({bool restoreSort = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _entries = [];
      _limited = false;
      _writable = false;
    });
    if (restoreSort) {
      try {
        final saved = await platform.invokeMethod<String>('browserSort');
        if (!mounted) return;
        _sort = _FileSort.values.firstWhere(
          (sort) => sort.name == saved,
          orElse: () => _FileSort.nameAscending,
        );
      } on PlatformException {
        // Keep the default if the preference is unavailable.
      }
      if (!mounted) return;
    }
    try {
      if (_recentTab) {
        final rows = await platform.invokeListMethod<Map<Object?, Object?>>(
          'recentEntries',
          {'images': widget.images},
        );
        if (!mounted) return;
        _entries = [
          for (final row in rows ?? []) _entry(row, row['tree'] as String),
        ];
      } else if (_trail.isEmpty) {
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
        _writable = list?['writable'] == true;
        _favorites
          ..clear()
          ..addAll((list?['favorites'] as List? ?? []).whereType<String>());
        _recents
          ..clear()
          ..addAll((list?['recents'] as List? ?? []).whereType<String>());
        _entries = [
          for (final Map<Object?, Object?> row
              in (list?['entries'] as List? ?? []))
            _entry(row, _trail.first.id),
        ];
      }
    } catch (_) {
      _error = 'Could not list this location. Check folder access or use Android’s picker.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setSort(_FileSort sort) async {
    setState(() => _sort = sort);
    try {
      await platform.invokeMethod<String>('saveBrowserSort', {
        'order': sort.name,
      });
    } on PlatformException {
      if (mounted && _sort == sort) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the sort order.')),
        );
      }
    }
  }

  Future<void> _chooseSort() async {
    final selected = await showDialog<_FileSort>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Sort by'),
        children: [
          for (final sort in _FileSort.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, sort),
              child: Row(
                children: [
                  Icon(
                    sort == _sort
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: sort == _sort
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  const SizedBox(width: 12),
                  Text(sort.label),
                ],
              ),
            ),
        ],
      ),
    );
    if (selected != null && mounted) await _setSort(selected);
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

  void _switchTab(bool recent) {
    if (_recentTab == recent) return;
    if (_loading || _picking) {
      _tabs.index = _recentTab ? 1 : 0;
      return;
    }
    _recentTab = recent;
    _multiSelect = false;
    _selected.clear();
    _search.clear();
    unawaited(_load());
  }

  Future<void> _choose({_Entry? entry, bool photoPicker = false}) async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final source = entry == null
          ? await chooseFile(images: widget.images, photoPicker: photoPicker)
          : await _pickEntry(entry);
      if (!mounted || source == null) return;
      Navigator.pop<List<Source>>(context, [source]);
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

  Future<Source?> _pickEntry(_Entry item) async {
    final raw = await platform.invokeMapMethod<Object?, Object?>('folderPick', {
      'tree': item.tree,
      'id': item.id,
    });
    return raw == null ? null : Source.android(raw);
  }

  Future<void> _chooseSelected() async {
    if (_selected.isEmpty) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final sources = <Source>[];
      final selected =
          _entries.where((item) => _selected.contains(_key(item))).toList()
            ..sort(_compareNames);
      for (final item in selected) {
        if (!mounted) return;
        final source = await _pickEntry(item);
        if (source == null)
          throw StateError('Selected file is no longer available');
        sources.add(source);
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
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.folder ? 'Folder' : 'File'),
            if (!item.folder)
              Text('Size: ${item.size < 0 ? 'Unknown' : fileSize(item.size)}'),
            Text('Modified: ${_modifiedDate(context, item.modified)}'),
            Text(
              'Location: ${item.location ?? _trail.map((e) => e.name).join(' / ')}',
            ),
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

  String _modifiedDate(BuildContext context, int? millis) =>
      millis == null || millis <= 0
      ? 'Unknown'
      : MaterialLocalizations.of(context)
            .formatCompactDate(DateTime.fromMillisecondsSinceEpoch(millis));

  int _compareEntries(_Entry a, _Entry b) {
    if (_showRecent) {
      return _recents.indexOf(a.id).compareTo(_recents.indexOf(b.id));
    }
    if (a.folder != b.folder) return a.folder ? -1 : 1;
    final order = switch (_sort) {
      _FileSort.nameAscending => _compareNames(a, b),
      _FileSort.nameDescending => _compareNames(b, a),
      _FileSort.newest => _compareMetadata(
        a.modified,
        b.modified,
        descending: true,
        minimum: 1,
      ),
      _FileSort.oldest => _compareMetadata(a.modified, b.modified, minimum: 1),
      _FileSort.smallest => a.folder ? 0 : _compareMetadata(a.size, b.size),
      _FileSort.largest =>
        a.folder ? 0 : _compareMetadata(a.size, b.size, descending: true),
    };
    return order != 0 ? order : _compareNames(a, b);
  }

  int _compareNames(_Entry a, _Entry b) {
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (byName != 0) return byName;
    final exactName = a.name.compareTo(b.name);
    return exactName != 0 ? exactName : a.id.compareTo(b.id);
  }

  int _compareMetadata(
    int? a,
    int? b, {
    bool descending = false,
    int minimum = 0,
  }) {
    // Missing values go last regardless of sort direction.
    if (a == null || a < minimum) return b == null || b < minimum ? 0 : 1;
    if (b == null || b < minimum) return -1;
    return descending ? b.compareTo(a) : a.compareTo(b);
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
        {'tree': item.tree, 'id': item.id},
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
        'tree': item.tree,
        'id': item.id,
      });
    } on PlatformException {
      if (mounted)
        setState(() => _error = 'No Android app can open this file.');
    }
  }

  void _toggleSelected(_EntryKey key) => setState(() {
    if (!_selected.add(key)) _selected.remove(key);
  });

  Widget _entryIcon(_Entry item) {
    if (item.folder) return const Icon(Icons.folder_outlined);
    if (!_isImage(item)) return const Icon(Icons.insert_drive_file_outlined);
    return _Thumbnail(
      key: ValueKey((_key(item), item.modified, item.size)),
      tree: item.tree,
      id: item.id,
    );
  }

  Future<String?> _askName(String name, {bool copy = false}) async {
    final form = GlobalKey<FormState>();
    final dot = name.lastIndexOf('.');
    final split = dot > 0 ? dot : name.length;
    var value = copy
        ? '${name.substring(0, split)} (copy)${name.substring(split)}'
        : name;
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(copy ? 'Name the copy' : 'Rename file'),
        scrollable: true,
        content: Form(
          key: form,
          child: TextFormField(
            autofocus: true,
            initialValue: value,
            decoration: const InputDecoration(labelText: 'File name'),
            onChanged: (text) => value = text,
            validator: (text) {
              final next = text?.trim() ?? '';
              if (next.isEmpty ||
                  next == '.' ||
                  next == '..' ||
                  RegExp(r'[/\\\x00-\x1f]').hasMatch(next)) {
                return 'Enter a valid file name';
              }
              if (next == name) return 'Enter a different name';
              return null;
            },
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
                Navigator.pop(context, value.trim());
            },
            child: Text(copy ? 'Copy' : 'Rename'),
          ),
        ],
      ),
    );
  }

  Future<void> _edit(String action, _Origin origin) async {
    if (_loading || _picking) return;
    final item = origin.item;
    final sameFolder =
        origin.tree == _trail.first.id && origin.parent == _directory;
    String? newName;
    if (action == 'rename' || (action == 'copy' && sameFolder)) {
      newName = await _askName(item.name, copy: action == 'copy');
      if (!mounted || newName == null) return;
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete file?'),
          scrollable: true,
          content: Text(
            'Delete “${item.name}” from ${_trail.last.name}? FossDrop cannot undo this.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      await platform.invokeMethod<String>('editFile', {
        'action': action,
        'tree': origin.tree,
        'parent': origin.parent,
        'id': item.id,
        'name': item.name,
        if (newName != null) 'newName': newName,
        if (action == 'delete') 'confirmed': true,
        if (action == 'copy' || action == 'move') ...{
          'destination': _trail.first.id,
          'directory': _directory,
        },
      });
      if (!mounted) return;
      _pending = null;
      _selected.clear();
      _search.clear();
      final message = switch (action) {
        'rename' => 'File renamed',
        'copy' => 'File copied',
        'move' => 'File moved',
        _ => 'File deleted',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      await _load();
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = error.message ?? 'Could not complete the file operation.';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      await _load();
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _destination(String action, _Entry item) {
    setState(() {
      _pending = (action: action, origin: _origin(item));
      _multiSelect = _showFavorites = _showRecent = false;
      _search.clear();
      _selected.clear();
    });
  }

  Widget? _destinationBar(bool busy) {
    final pending = _pending;
    if (pending == null) return null;
    final move = pending.action == 'move';
    final same =
        _trail.isNotEmpty &&
        pending.origin.tree == _trail.first.id &&
        pending.origin.parent == _directory;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${move ? 'Move' : 'Copy'} ${pending.origin.item.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              _trail.isEmpty || (move && same)
                  ? 'Choose a destination folder'
                  : _trail.map((e) => e.name).join(' / '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => _pending = null),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: busy || !_writable || (move && same)
                      ? null
                      : () => _edit(pending.action, pending.origin),
                  child: Text(move ? 'Move here' : 'Copy here'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final busy = _loading || _picking;
      final root = _trail.isEmpty;
      final choosing = _pending != null;
      final browseRoot = root && !_recentTab;
      final items = _entries
          .where((item) => item.folder || !widget.images || _isImage(item))
          .where(
            (item) =>
                item.name.toLowerCase().contains(_search.text.toLowerCase()),
          )
          .where((item) => !_showFavorites || _favorites.contains(item.id))
          .where((item) => !_showRecent || _recents.contains(item.id))
          .toList();
      if (!_recentTab) items.sort(_compareEntries);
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
            bottom: root && !choosing
                ? TabBar(
                    controller: _tabs,
                    onTap: (index) => _switchTab(index == 1),
                    tabs: const [
                      Tab(text: 'Browse'),
                      Tab(text: 'Recent'),
                    ],
                  )
                : null,
            actions: [
              if (!root && !choosing)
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
              if (!root && !choosing)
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
                  tooltip: 'Sort by',
                  icon: const Icon(Icons.sort),
                  onPressed: busy ? null : _chooseSort,
                ),
              if (!browseRoot && !choosing)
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
          bottomNavigationBar: _destinationBar(busy),
          body: SafeArea(
            child: CustomScrollView(
              key: ValueKey((
                _recentTab,
                _trail.isEmpty ? null : _trail.last.id,
              )),
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (browseRoot) ...[
                        if (widget.images && !choosing)
                          ListTile(
                            leading: const Icon(Icons.photo_library_outlined),
                            title: const Text('Open Android photo picker'),
                            onTap: busy
                                ? null
                                : () => _choose(photoPicker: true),
                          ),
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
                        if (!choosing)
                          ListTile(
                            leading: const Icon(Icons.open_in_new),
                            title: Text(
                              widget.images
                                  ? 'Browse images with Android Files'
                                  : 'Browse all files with Android',
                            ),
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
                            trailing: choosing
                                ? null
                                : IconButton(
                                    tooltip: 'Remove folder access',
                                    onPressed: busy
                                        ? null
                                        : () => _forget(folder),
                                    icon: const Icon(Icons.link_off),
                                  ),
                          ),
                      ],
                      if (!browseRoot)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: TextField(
                            controller: _search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: _recentTab
                                  ? 'Search recent files'
                                  : 'Search this folder',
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
                      if (!root && !_writable && !busy && _error == null)
                        const ListTile(
                          subtitle: Text(
                            'Read only. Add this location again to request write access.',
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
                      if (_multiSelect && !browseRoot)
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
                      if (!busy && !browseRoot && !choosing && items.isEmpty)
                        ListTile(
                          subtitle: Text(
                            _recentTab
                                ? (_search.text.isNotEmpty
                                      ? 'No matching recent files.'
                                      : 'Files picked in this browser will appear here.')
                                : 'This folder has no selectable files.',
                          ),
                        ),
                    ],
                  ),
                ),
                SliverList.builder(
                  itemCount: browseRoot ? 0 : items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final key = _key(item);
                    final selected = _selected.contains(key);
                    final icon = _entryIcon(item);
                    final size = !item.folder && item.size >= 0
                        ? fileSize(item.size)
                        : null;
                    final subtitle = [item.location, size].nonNulls.join(' · ');
                    return ListTile(
                      key: ValueKey(key),
                      leading: _multiSelect && !item.folder
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Checkbox(
                                  value: selected,
                                  onChanged: busy
                                      ? null
                                      : (_) => _toggleSelected(key),
                                ),
                                if (_isImage(item)) icon,
                              ],
                            )
                          : icon,
                      title: Text(item.name),
                      subtitle: subtitle.isEmpty
                          ? null
                          : Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      enabled: !choosing || item.folder,
                      onTap: busy || (choosing && !item.folder)
                          ? null
                          : item.folder
                          ? () => _go((id: item.id, name: item.name))
                          : _multiSelect
                          ? () => _toggleSelected(key)
                          : () => _choose(entry: item),
                      onLongPress: busy || item.folder || choosing
                          ? null
                          : () => _preview(item),
                      trailing: item.folder || choosing
                          ? null
                          : PopupMenuButton<String>(
                              enabled: !busy,
                              onSelected: (action) {
                                if (action == 'favorite')
                                  unawaited(_toggleFavorite(item));
                                if (action == 'details') _details(item);
                                if (action == 'preview') _preview(item);
                                if (action == 'open') _open(item);
                                if (action == 'rename' || action == 'delete')
                                  unawaited(_edit(action, _origin(item)));
                                if (action == 'copy' || action == 'move')
                                  _destination(action, item);
                              },
                              itemBuilder: (context) => [
                                if (!_recentTab)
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
                                if (!_recentTab) ...[
                                  PopupMenuItem(
                                    value: 'rename',
                                    enabled: _writable,
                                    child: const Text('Rename'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'copy',
                                    child: Text('Copy'),
                                  ),
                                  PopupMenuItem(
                                    value: 'move',
                                    enabled: _writable,
                                    child: const Text('Move'),
                                  ),
                                  PopupMenuItem(
                                    value: 'delete',
                                    enabled: _writable,
                                    child: const Text('Delete'),
                                  ),
                                ],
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

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({required this.tree, required this.id, super.key});

  final String tree, id;

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final _bytes = platform.invokeMethod<Uint8List>('folderThumbnail', {
    'tree': widget.tree,
    'id': widget.id,
  });

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 40,
    child: FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        const fallback = Icon(Icons.image_outlined);
        final bytes = snapshot.data;
        if (bytes == null) return fallback;
        return ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: Image.memory(
            bytes,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => fallback,
          ),
        );
      },
    ),
  );
}
