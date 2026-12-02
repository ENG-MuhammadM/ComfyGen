import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import 'glass.dart';
import 'save_image.dart';
import 'video_view.dart';

bool _isVideo(String p) => RegExp(r'\.(mp4|webm)$', caseSensitive: false).hasMatch(p);

/// Local cache so the gallery still shows what it has seen while the server is off.
class _Cache {
  static Directory get dir {
    final base = Platform.environment['LOCALAPPDATA'] ?? Platform.environment['HOME'] ?? Directory.systemTemp.path;
    return Directory('$base${Platform.pathSeparator}ComfyGen${Platform.pathSeparator}gallery')
      ..createSync(recursive: true);
  }

  static File _file(String path) => File('${dir.path}${Platform.pathSeparator}${path.replaceAll('/', '__')}');
  static Uint8List? get(String path) {
    final f = _file(path);
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  static void put(String path, Uint8List b) => _file(path).writeAsBytesSync(b);

  static File get _index => File('${dir.path}${Platform.pathSeparator}index.json');
  static List<String> loadIndex() {
    try {
      return [for (final p in jsonDecode(_index.readAsStringSync()) as List) '$p'];
    } catch (_) {
      return [];
    }
  }

  static void saveIndex(List<String> items) => _index.writeAsStringSync(jsonEncode(items));
}

/// Everything ComfyGen made on the server, from any computer, newest first.
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key, required this.controller, this.pickImage = false});
  final AppController controller;

  /// Pick mode: shows images only, and tapping one returns (bytes, filename).
  final bool pickImage;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  List<String> _items = _Cache.loadIndex();
  Set<String> _pinned = {};
  Set<String> _deleted = {};
  Map<String, String> _ids = {};

  List<String> get _shown {
    final l = _items
        .where((p) => !_deleted.contains(p))
        .where(
          (p) => _filter == 'All' || (_filter == 'Pinned' ? _pinned.contains(p) : (_filter == 'Videos') == _isVideo(p)),
        )
        .toList();
    return [...l.where(_pinned.contains), ...l.where((p) => !_pinned.contains(p))];
  }

  Future<void> _tag(String path, String tag, {bool remove = false}) async {
    final client = widget.controller.client;
    final id = _ids[path];
    if (client == null || id == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Not available: connect to the server (needs a recent ComfyUI).')));
      return;
    }
    try {
      await client.tagAsset(id, tag, remove: remove);
      if (!mounted) return;
      setState(() {
        final set = tag == 'comfygen-pinned' ? _pinned : _deleted;
        remove ? set.remove(path) : set.add(path);
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _change({String? pin, String? unpin, String? delete}) async {
    if (pin != null) await _tag(pin, 'comfygen-pinned');
    if (unpin != null) await _tag(unpin, 'comfygen-pinned', remove: true);
    if (delete != null) await _tag(delete, 'comfygen-deleted');
  }

  Future<void> _confirmDelete(String path) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete from Gallery?'),
        content: Text('${path.split('/').last} will be removed from the Gallery on every device.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) await _change(delete: path);
  }

  late String _filter = widget.pickImage ? 'Images' : 'All';
  bool _syncing = false;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _sync();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _sync());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _sync() async {
    final client = widget.controller.client;
    if (client == null) {
      setState(() => _error = 'Not connected. Showing what was saved on this PC.');
      return;
    }
    setState(() => _syncing = true);
    try {
      final items = await client.listGenerated();
      Map<String, (String, Set<String>)> assets = {};
      try {
        assets = await client.galleryAssets();
      } catch (_) {} // older ComfyUI without the asset API: no pin/delete
      _Cache.saveIndex(items);
      if (mounted) {
        setState(() {
          _items = items;
          _ids = {for (final e in assets.entries) e.key: e.value.$1};
          _pinned = {
            for (final e in assets.entries)
              if (e.value.$2.contains('comfygen-pinned')) e.key,
          };
          _deleted = {
            for (final e in assets.entries)
              if (e.value.$2.contains('comfygen-deleted')) e.key,
          };
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Server unreachable. Showing what was saved on this PC.');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _open(int index) async {
    if (widget.pickImage) {
      final path = _shown[index];
      try {
        final b = await _load(widget.controller, path);
        if (b != null && mounted) Navigator.of(context).pop((b, path.split('/').last));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _Viewer(items: _shown, index: index, controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pickImage ? 'Pick a start image' : 'Gallery'),
        actions: [
          IconButton(
            tooltip: 'Sync with the server',
            icon: _syncing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync),
            onPressed: _syncing ? null : _sync,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!widget.pickImage)
            Padding(
              padding: const EdgeInsets.all(12),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'All', label: Text('All')),
                  ButtonSegment(value: 'Images', label: Text('Images'), icon: Icon(Icons.image_outlined)),
                  ButtonSegment(value: 'Videos', label: Text('Videos'), icon: Icon(Icons.movie_outlined)),
                  ButtonSegment(value: 'Pinned', label: Text('Pinned'), icon: Icon(Icons.push_pin_outlined)),
                ],
                selected: {_filter},
                onSelectionChanged: (s) => setState(() => _filter = s.first),
              ),
            ),
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.orange)),
          Expanded(
            child: shown.isEmpty
                ? Center(child: Text(_syncing ? 'Loading…' : 'Nothing here yet.'))
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 220,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                    ),
                    itemCount: shown.length,
                    itemBuilder: (_, i) => InkWell(
                      onTap: () => _open(i),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: _Thumb(path: shown[i], controller: widget.controller),
                          ),
                          if (!widget.pickImage)
                            _HoverActions(
                              pinned: _pinned.contains(shown[i]),
                              onPin: () =>
                                  _pinned.contains(shown[i]) ? _change(unpin: shown[i]) : _change(pin: shown[i]),
                              onDelete: () => _confirmDelete(shown[i]),
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

Future<Uint8List?> _load(AppController c, String path) async {
  final cached = _Cache.get(path);
  if (cached != null) return cached;
  final client = c.client;
  if (client == null) return null;
  final b = await client.outputFile(path);
  _Cache.put(path, b);
  return b;
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.path, required this.controller});
  final String path;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_isVideo(path)) {
      return Container(
        color: scheme.surfaceContainerHighest,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.play_circle_outline, size: 48),
            Padding(
              padding: const EdgeInsets.all(6),
              child: Text(path.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      );
    }
    return FutureBuilder<Uint8List?>(
      future: _load(controller, path),
      builder: (_, s) => s.data != null
          ? Image.memory(s.data!, fit: BoxFit.cover, cacheWidth: 440)
          : Container(
              color: scheme.surfaceContainerHighest,
              child: Center(
                child: s.connectionState == ConnectionState.waiting
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : const Icon(Icons.cloud_off),
              ),
            ),
    );
  }
}

class _Viewer extends StatefulWidget {
  const _Viewer({required this.items, required this.index, required this.controller});
  final List<String> items;
  final int index;
  final AppController controller;

  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  late int _i = widget.index;
  Uint8List? _bytes;
  String? _error;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _show(_i);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _show(int i) async {
    setState(() => (_i = i, _bytes = null, _error = null));
    try {
      final b = await _load(widget.controller, widget.items[i]);
      if (mounted && _i == i) setState(() => b == null ? _error = 'Server unreachable.' : _bytes = b);
    } catch (e) {
      if (mounted && _i == i) setState(() => _error = '$e');
    }
  }

  String get _name => widget.items[_i].split('/').last;

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (e) {
        if (e is! KeyDownEvent) return;
        if (e.logicalKey == LogicalKeyboardKey.arrowRight && _i < widget.items.length - 1) _show(_i + 1);
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft && _i > 0) _show(_i - 1);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('$_name  (${_i + 1} of ${widget.items.length})'),
          actions: [
            IconButton(
              tooltip: 'Previous',
              icon: const Icon(Icons.chevron_left),
              onPressed: _i > 0 ? () => _show(_i - 1) : null,
            ),
            IconButton(
              tooltip: 'Next',
              icon: const Icon(Icons.chevron_right),
              onPressed: _i < widget.items.length - 1 ? () => _show(_i + 1) : null,
            ),
            IconButton(
              tooltip: 'Save',
              icon: const Icon(Icons.download),
              onPressed: b == null
                  ? null
                  : () async {
                      final m = await saveImage(b, _name);
                      if (m != null && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
                      }
                    },
            ),
            Builder(
              builder: (bc) => IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.share),
                onPressed: b == null ? null : () => shareImage(bc, b, _name),
              ),
            ),
          ],
        ),
        body: Center(
          child: _error != null
              ? Text(_error!)
              : b == null
              ? const CircularProgressIndicator()
              : _isVideo(_name)
              ? VideoView(key: ValueKey(_i), bytes: b, filename: _name)
              : InteractiveViewer(child: Image.memory(b)),
        ),
      ),
    );
  }
}

/// Small glass pin/delete buttons that appear while the mouse is over a tile.
/// A pinned tile keeps a small pin badge so it stays recognisable.
class _HoverActions extends StatefulWidget {
  const _HoverActions({required this.pinned, required this.onPin, required this.onDelete});
  final bool pinned;
  final VoidCallback onPin;
  final VoidCallback onDelete;

  @override
  State<_HoverActions> createState() => _HoverActionsState();
}

class _HoverActionsState extends State<_HoverActions> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        children: [
          Positioned(
            top: 6,
            right: 6,
            child: AnimatedOpacity(
              opacity: _hover ? 1 : 0,
              duration: const Duration(milliseconds: 150),
              child: IgnorePointer(
                ignoring: !_hover,
                child: Row(
                  children: [
                    _GlassIconButton(
                      tip: widget.pinned ? 'Unpin' : 'Pin',
                      icon: widget.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                      tint: accentOf(context),
                      onTap: widget.onPin,
                    ),
                    const SizedBox(width: 6),
                    _GlassIconButton(
                      tip: 'Delete',
                      icon: Icons.delete_outline,
                      tint: const Color(0xFFD64545),
                      onTap: widget.onDelete,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.pinned && !_hover)
            const Positioned(
              top: 6,
              left: 6,
              child: Glass(radius: 12, blur: 12, padding: EdgeInsets.all(4), child: Icon(Icons.push_pin, size: 12)),
            ),
        ],
      ),
    );
  }
}

/// Glass icon button that tints and lifts while hovered.
class _GlassIconButton extends StatefulWidget {
  const _GlassIconButton({required this.tip, required this.icon, required this.tint, required this.onTap});
  final String tip;
  final IconData icon;
  final Color tint;
  final VoidCallback onTap;

  @override
  State<_GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<_GlassIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(14);
    return Tooltip(
      message: widget.tip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _hover ? 1.08 : 1,
            duration: const Duration(milliseconds: 140),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              decoration: BoxDecoration(
                borderRadius: r,
                boxShadow: [
                  BoxShadow(
                    color: (_hover ? widget.tint : Colors.black).withValues(alpha: _hover ? 0.35 : 0.12),
                    blurRadius: _hover ? 16 : 8,
                    offset: Offset(0, _hover ? 5 : 2),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: r,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      borderRadius: r,
                      color: _hover
                          ? widget.tint.withValues(alpha: 0.85)
                          : Colors.white.withValues(alpha: isDark(context) ? 0.12 : 0.55),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: isDark(context) ? 0.2 : (_hover ? 0.9 : 0.7)),
                      ),
                    ),
                    child: Icon(widget.icon, size: 16, color: _hover ? Colors.white : inkOf(context)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
