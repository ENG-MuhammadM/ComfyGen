import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/comfy_client.dart';
import '../comfy/model_store.dart';
import 'model_info_screen.dart';

/// Find new models on Hugging Face and download them onto the ComfyUI server.
class _HfBrowse extends StatefulWidget {
  const _HfBrowse({required this.controller});
  final AppController controller;

  @override
  State<_HfBrowse> createState() => _HfBrowseState();
}

class _HfBrowseState extends State<_HfBrowse> {
  final _search = ModelSearch();
  final _query = TextEditingController();
  List<RemoteRepo>? _repos;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _search.search(_query.text);
      setState(() => _repos = r);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _cat = 'All';

  List<Widget> _groupedTiles(ThemeData theme) {
    final repos = _repos ?? const <RemoteRepo>[];
    final out = <Widget>[];
    for (final c in trendingCategories) {
      if (_cat != 'All' && _cat != c) continue;
      final inCat = repos.where((r) => r.category == c).toList();
      if (inCat.isEmpty) continue;
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(c, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary)),
        ),
      );
      if (c == 'Not ready for ComfyUI') {
        out.add(
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('Split into parts, GGUF, or no single ComfyUI file. These need extra steps to use.'),
          ),
        );
      }
      final fams = <String, List<RemoteRepo>>{};
      for (final r in inCat) {
        fams.putIfAbsent(r.family, () => []).add(r);
      }
      final names = fams.keys.toList()..sort((a, b) => a == 'Other' ? 1 : (b == 'Other' ? -1 : a.compareTo(b)));
      for (final f in names) {
        out.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 16, 0),
            child: Text(f, style: theme.textTheme.labelLarge),
          ),
        );
        for (final r in fams[f]!) {
          out.add(
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: Text(r.id),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${r.downloads} downloads · ${r.likes} likes'
                    '${r.lastModified != null ? ' · updated ${r.lastModified!.toLocal().toString().split(' ').first}' : ''}',
                  ),
                  for (final n in r.notes) Text(n, style: const TextStyle(color: Colors.orange)),
                ],
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openRepo(r),
            ),
          );
        }
      }
    }
    return out;
  }

  Future<void> _openRepo(RemoteRepo repo) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ModelInfoScreen(repo: repo.id, controller: widget.controller),
      ),
    );
    return;
    // ignore: dead_code
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: 0.85,
        child: _RepoFiles(repo: repo, search: _search),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _run(),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search Hugging Face, e.g. "flux", "wan 2.2", "z-image"…',
                  helperText: 'Open a model to see its info and download its files to the server.',
                  suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _run),
                ),
              ),
            ),
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (_repos != null)
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final c in ['All', ...trendingCategories])
                      if (c == 'All' || _repos!.any((r) => r.category == c))
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(c == 'All' ? 'All' : '$c (${_repos!.where((r) => r.category == c).length})'),
                            selected: _cat == c,
                            onSelected: (_) => setState(() => _cat = c),
                          ),
                        ),
                  ],
                ),
              ),
            Expanded(child: ListView(children: _groupedTiles(theme))),
          ],
        ),
      ),
    );
  }
}

class _RepoFiles extends StatefulWidget {
  const _RepoFiles({required this.repo, required this.search});
  final RemoteRepo repo;
  final ModelSearch search;

  @override
  State<_RepoFiles> createState() => _RepoFilesState();
}

class _RepoFilesState extends State<_RepoFiles> {
  List<RemoteModelFile>? _files;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.search
        .files(widget.repo.id)
        .then(
          (f) => mounted ? setState(() => _files = f) : null,
          onError: (Object e) => mounted ? setState(() => _error = '$e') : null,
        );
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    return Column(
      children: [
        ListTile(
          title: Text(widget.repo.id, style: Theme.of(context).textTheme.titleMedium),
          subtitle: SelectableText('https://huggingface.co/${widget.repo.id}'),
        ),
        const Divider(height: 1),
        if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
        if (files == null && _error == null) const LinearProgressIndicator(),
        if (files != null && files.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No model files (.safetensors / .gguf) in this repo.'),
          ),
        if (files != null)
          Expanded(
            child: ListView.builder(
              itemCount: files.length,
              itemBuilder: (context, i) {
                final f = files[i];
                return ListTile(
                  title: Text(f.path, style: const TextStyle(fontSize: 14)),
                  subtitle: Text('${f.sizeLabel} · goes in models/${f.suggestedFolder}'),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// "Get new models": download from ComfyUI-Manager's list, or browse Hugging Face.
class ModelsScreen extends StatelessWidget {
  const ModelsScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Get new models'),
        bottom: const TabBar(
          tabs: [
            Tab(icon: Icon(Icons.download), text: 'Download to server'),
            Tab(icon: Icon(Icons.travel_explore), text: 'Browse Hugging Face'),
          ],
        ),
      ),
      body: TabBarView(
        children: [
          _CatalogTab(controller: controller),
          _HfBrowse(controller: controller),
        ],
      ),
    ),
  );
}

class _CatalogTab extends StatefulWidget {
  const _CatalogTab({required this.controller});
  final AppController controller;

  @override
  State<_CatalogTab> createState() => _CatalogTabState();
}

class _CatalogTabState extends State<_CatalogTab> {
  List<CatalogModel>? _all;
  String? _error;
  String _filter = '';
  String _category = categoryOrder.first;
  final _running = <String, String>{}; // filename -> status text
  final _polls = <Timer>[];
  final _order = <String>[]; // queued filenames, Manager runs them one at a time
  final _names = <String, String>{};
  final _pct = <String, double>{};
  Timer? _logPoll;

  /// Manager doesn't report progress, so read the percentage from the server log.
  void _startLogPoll() {
    _logPoll ??= Timer.periodic(const Duration(seconds: 2), (_) async {
      final active = _order.where((f) => _running.containsKey(f) && !_running[f]!.startsWith('Failed'));
      if (active.isEmpty) {
        _logPoll?.cancel();
        _logPoll = null;
        return;
      }
      final current = active.first;
      try {
        final raw = await widget.controller.client!.getJson('/internal/logs/raw');
        final entries = (raw is Map ? raw['entries'] as List? : null) ?? const [];
        final tail = entries.skip(entries.length > 80 ? entries.length - 80 : 0).map((e) => '${(e as Map)['m']}');
        final text = tail.join('\n');
        // Only trust percentages logged after this file was mentioned, when it is.
        final at = text.lastIndexOf(current);
        final scope = at >= 0 ? text.substring(at) : text;
        final m = RegExp(r'(\d{1,3}(?:\.\d+)?)\s*%').allMatches(scope).lastOrNull;
        if (m != null && mounted) {
          setState(() => _pct[current] = (double.parse(m.group(1)!) / 100).clamp(0.0, 1.0));
        }
      } catch (_) {}
    });
  }

  /// null = waiting, -1 = running without a percentage, else 0..1.
  double? _progressOf(String f) {
    final active = _order.where((x) => _running.containsKey(x) && !_running[x]!.startsWith('Failed')).toList();
    if (active.isEmpty || active.first != f) return null;
    return _pct[f] ?? -1;
  }

  Widget _bar(String f) {
    final p = _progressOf(f);
    if (p == null) return const Text('Waiting');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 140, child: LinearProgressIndicator(value: p < 0 ? null : p)),
        if (p >= 0) Padding(padding: const EdgeInsets.only(left: 6), child: Text('${(p * 100).round()}%')),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    fetchManagerCatalog().then(
      (l) => mounted ? setState(() => _all = l.where((m) => m.keep).toList()) : null,
      onError: (Object e) => mounted ? setState(() => _error = '$e') : null,
    );
  }

  @override
  void dispose() {
    for (final t in _polls) {
      t.cancel();
    }
    _logPoll?.cancel();
    super.dispose();
  }

  bool _installed(CatalogModel m) => m.onServer(widget.controller.serverFolders);

  Future<void> _download(CatalogModel m) async {
    final client = widget.controller.client;
    final all = _all;
    if (client == null || all == null) return;
    final req = requirementsFor(m);
    final needs = resolveNeeds(m, all, widget.controller.serverFileNames);
    final ticked = {
      for (final n in needs)
        if (!n.onServer && n.offer != null) n.offer!.filename: true,
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Download to your server?'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.name, style: Theme.of(ctx).textTheme.titleSmall),
                Text('${m.filename}${m.size.isNotEmpty ? ' (${m.size})' : ''} → models/${m.savePath}'),
                if (req.note != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Icon(Icons.info_outline, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Text(req.note!)),
                    ],
                  ),
                ],
                if (needs.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Also needed to run it', style: Theme.of(ctx).textTheme.titleSmall),
                  for (final n in needs)
                    if (n.onServer)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.check_circle, color: Colors.green),
                        title: Text(n.need.label),
                        subtitle: const Text('Already on your server'),
                      )
                    else if (n.offer != null)
                      CheckboxListTile(
                        dense: true,
                        value: ticked[n.offer!.filename] ?? false,
                        onChanged: (v) => setD(() => ticked[n.offer!.filename] = v ?? false),
                        title: Text(n.need.label),
                        subtitle: Text('${n.offer!.filename}${n.offer!.size.isNotEmpty ? ' (${n.offer!.size})' : ''}'),
                      )
                    else
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.warning_amber, color: Colors.orange),
                        title: Text(n.need.label),
                        subtitle: const Text("Not on the Manager list; you'll need to add it yourself"),
                      ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Download')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final extras = [
      for (final n in needs)
        if (!n.onServer && n.offer != null && (ticked[n.offer!.filename] ?? false)) n.offer!,
    ];
    for (final item in [m, ...extras]) {
      await _queue(client, item);
    }
  }

  Future<void> _queue(ComfyClient client, CatalogModel m) async {
    final dl = ServerDownloader(client);
    try {
      final uiId = await dl.download(m);
      setState(() {
        _running[m.filename] = 'Downloading on server…';
        _order
          ..remove(m.filename)
          ..add(m.filename);
        _names[m.filename] = m.name;
        _pct.remove(m.filename);
      });
      _startLogPoll();
      _polls.add(
        Timer.periodic(const Duration(seconds: 4), (t) async {
          try {
            final r = await dl.result(uiId);
            if (r == null || !mounted) return;
            t.cancel();
            if (r == 'success') {
              await widget.controller.connect();
              setState(() {
                _running.remove(m.filename);
                _order.remove(m.filename);
              });
              _toast('${m.name} is on your server. Model list refreshed.');
            } else {
              setState(() => _running[m.filename] = 'Failed: ${friendlyDownloadError(r)}');
            }
          } catch (_) {}
        }),
      );
    } catch (e) {
      setState(() => _running[m.filename] = 'Failed: ${friendlyDownloadError('$e')}');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final all = _all ?? const <CatalogModel>[];
    final searching = _filter.isNotEmpty;
    final shown = all.where((m) => searching ? m.matches(_filter) : m.category == _category).toList();
    // Group by base.
    final groups = <String, List<CatalogModel>>{};
    for (final m in shown) {
      groups.putIfAbsent(searching ? m.category : m.section, () => []).add(m);
    }
    final keys = groups.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final counts = <String, int>{};
    for (final m in all) {
      counts[m.category] = (counts[m.category] ?? 0) + 1;
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          children: [
            for (final f in _order.where((x) => _running.containsKey(x) && !_running[x]!.startsWith('Failed')).take(4))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    const Icon(Icons.downloading, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_names[f] ?? f, overflow: TextOverflow.ellipsis)),
                    _bar(f),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                onChanged: (t) => setState(() => _filter = t.trim()),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search all models, e.g. "flux", "wan 2.2", "qwen"…',
                  helperText: "ComfyUI-Manager's model list: the models your server is allowed to download",
                ),
              ),
            ),
            if (!searching)
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    for (final c in categoryOrder)
                      if ((counts[c] ?? 0) > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: Text('$c (${counts[c]})'),
                            selected: _category == c,
                            onSelected: (_) => setState(() => _category = c),
                          ),
                        ),
                  ],
                ),
              ),
            if (_all == null && _error == null) const LinearProgressIndicator(),
            if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
            Expanded(
              child: ListView(
                children: [
                  for (final k in keys) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Text(k, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
                    ),
                    for (final m in groups[k]!) _tile(m, theme),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(CatalogModel m, ThemeData theme) {
    final status = _running[m.filename];
    final installed = _installed(m);
    final req = requirementsFor(m);
    final repo = hfRepoFrom('${m.raw['reference'] ?? ''}') ?? hfRepoFrom('${m.raw['url'] ?? ''}');
    return ListTile(
      leading: IconButton(
        tooltip: 'Model info',
        icon: const Icon(Icons.info_outline),
        onPressed: repo == null
            ? null
            : () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ModelInfoScreen(repo: repo, title: m.name, controller: widget.controller),
                ),
              ),
      ),
      title: Text(m.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              m.filename,
              if (m.size.isNotEmpty) m.size,
              if (req.needs.isNotEmpty) 'needs ${req.needs.length} more file${req.needs.length == 1 ? '' : 's'}',
              ?req.note,
              ?status,
            ].join(' · '),
            style: status != null && status.startsWith('Failed') ? TextStyle(color: theme.colorScheme.error) : null,
          ),
          if (m.noReadySetup) const Text('No ready setup in ComfyGen yet', style: TextStyle(color: Colors.orange)),
        ],
      ),
      trailing: installed
          ? const Chip(label: Text('On server'), avatar: Icon(Icons.check, size: 16))
          : status != null && !status.startsWith('Failed')
          ? _bar(m.filename)
          : FilledButton.tonalIcon(
              onPressed: () => _download(m),
              icon: const Icon(Icons.download),
              label: const Text('To server'),
            ),
    );
  }
}
