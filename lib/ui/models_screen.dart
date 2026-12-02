import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/model_store.dart';

/// Find new models on Hugging Face and download them onto the ComfyUI server.
class _HfBrowse extends StatefulWidget {
  const _HfBrowse();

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

  Future<void> _openRepo(RemoteRepo repo) async {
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
                  helperText:
                      'Browse only. Downloads go through the "Download to server" tab, which ComfyUI-Manager allows.',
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
            Expanded(
              child: ListView.separated(
                itemCount: _repos?.length ?? 0,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final r = _repos![i];
                  return ListTile(
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text(r.id),
                    subtitle: Text(
                      '${r.downloads} downloads · ${r.likes} likes'
                      '${r.lastModified != null ? ' · updated ${r.lastModified!.toLocal().toString().split(' ').first}' : ''}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _openRepo(r),
                  );
                },
              ),
            ),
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
          const _HfBrowse(),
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
  final _running = <String, String>{}; // filename -> status text
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    fetchManagerCatalog().then(
      (l) => mounted ? setState(() => _all = l.reversed.toList()) : null,
      onError: (Object e) => mounted ? setState(() => _error = '$e') : null,
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool _installed(CatalogModel m) => widget.controller.serverFileNames.contains(m.filename);

  Future<void> _download(CatalogModel m) async {
    final client = widget.controller.client;
    if (client == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Download to your server?'),
        content: Text('${m.name}\n${m.filename}${m.size.isNotEmpty ? ' (${m.size})' : ''}\ninto models/${m.savePath}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Download')),
        ],
      ),
    );
    if (ok != true) return;
    final dl = ServerDownloader(client);
    try {
      final uiId = await dl.download(m);
      setState(() => _running[m.filename] = 'Downloading on server…');
      final timer = Timer.periodic(const Duration(seconds: 4), (t) async {
        try {
          final r = await dl.result(uiId);
          if (r == null || !mounted) return;
          t.cancel();
          if (r == 'success') {
            await widget.controller.connect();
            setState(() => _running.remove(m.filename));
            _toast('${m.name} is on your server. Model list refreshed.');
          } else {
            setState(() => _running[m.filename] = 'Failed: $r');
          }
        } catch (_) {}
      });
      _poll = timer;
    } catch (e) {
      setState(() => _running[m.filename] = 'Failed: $e');
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final all = _all;
    final shown = all == null
        ? const <CatalogModel>[]
        : all.where((m) => _filter.isEmpty || m.matches(_filter)).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                onChanged: (t) => setState(() => _filter = t.trim()),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Filter, e.g. "flux", "wan", "lora", "vae"…',
                  helperText: "ComfyUI-Manager's model list: the models your server is allowed to download",
                ),
              ),
            ),
            if (all == null && _error == null) const LinearProgressIndicator(),
            if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
            Expanded(
              child: ListView.separated(
                itemCount: shown.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final m = shown[i];
                  final status = _running[m.filename];
                  final installed = _installed(m);
                  return ListTile(
                    title: Text(m.name),
                    subtitle: Text(
                      [
                        if (m.type.isNotEmpty) m.type,
                        if (m.base.isNotEmpty) m.base,
                        if (m.size.isNotEmpty) m.size,
                        'models/${m.savePath}',
                        ?status,
                      ].join(' · '),
                      style: status != null && status.startsWith('Failed')
                          ? TextStyle(color: theme.colorScheme.error)
                          : null,
                    ),
                    trailing: installed
                        ? const Chip(label: Text('Installed'), avatar: Icon(Icons.check, size: 16))
                        : status != null && !status.startsWith('Failed')
                        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                        : FilledButton.tonalIcon(
                            onPressed: () => _download(m),
                            icon: const Icon(Icons.download),
                            label: const Text('To server'),
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
