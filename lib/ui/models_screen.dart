import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/model_store.dart';

/// Find new models on Hugging Face and download them onto the ComfyUI server.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  final _search = ModelSearch();
  final _query = TextEditingController();
  List<RemoteRepo>? _repos;
  String? _error;
  bool _loading = false;
  String? _queueText;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _poll?.cancel();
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
        child: _RepoFiles(repo: repo, search: _search, onDownload: _download),
      ),
    );
  }

  Future<void> _download(RemoteModelFile f, String folder) async {
    final client = widget.controller.client;
    if (client == null) {
      _toast('Connect to the server first');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Download to your server?'),
        content: Text('${f.filename} (${f.sizeLabel})\nfrom ${f.repo}\ninto ComfyUI/models/$folder'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Download')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ServerDownloader(client).download(f, folder);
      _toast('Download started on the server');
      _watchQueue();
    } catch (e) {
      _toast('Download failed: $e');
    }
  }

  void _watchQueue() {
    _poll?.cancel();
    final client = widget.controller.client;
    if (client == null) return;
    final dl = ServerDownloader(client);
    _poll = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final s = await dl.status();
        final total = s['total_count'] ?? s['total'] ?? 0;
        final done = s['done_count'] ?? s['done'] ?? 0;
        final busy = s['is_processing'] == true || (s['in_progress_count'] ?? 0) != 0;
        if (!mounted) return;
        setState(() => _queueText = busy ? 'Downloading on server… ($done of $total done)' : null);
        if (!busy) {
          _poll?.cancel();
          await widget.controller.connect();
          _toast('Download finished. Model list refreshed.');
        }
      } catch (_) {}
    });
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Get new models')),
      body: Center(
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
                    helperText: _query.text.isEmpty ? 'Showing the newest ComfyUI-ready models (Comfy-Org)' : null,
                    suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _run),
                  ),
                ),
              ),
              if (_queueText != null)
                ListTile(
                  leading: const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                  title: Text(_queueText!),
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
      ),
    );
  }
}

class _RepoFiles extends StatefulWidget {
  const _RepoFiles({required this.repo, required this.search, required this.onDownload});
  final RemoteRepo repo;
  final ModelSearch search;
  final Future<void> Function(RemoteModelFile, String) onDownload;

  @override
  State<_RepoFiles> createState() => _RepoFilesState();
}

class _RepoFilesState extends State<_RepoFiles> {
  List<RemoteModelFile>? _files;
  String? _error;
  final _folders = <String, String>{};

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
          subtitle: const Text('Pick a file and the folder it goes in on your server'),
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
                final folder = _folders[f.path] ?? f.suggestedFolder;
                return ListTile(
                  title: Text(f.path, style: const TextStyle(fontSize: 14)),
                  subtitle: Row(
                    children: [
                      Text(f.sizeLabel),
                      const SizedBox(width: 16),
                      const Text('→ models/'),
                      DropdownButton<String>(
                        value: folder,
                        isDense: true,
                        items: [for (final m in modelFolders) DropdownMenuItem(value: m, child: Text(m))],
                        onChanged: (v) => setState(() => _folders[f.path] = v ?? folder),
                      ),
                    ],
                  ),
                  trailing: FilledButton.tonalIcon(
                    onPressed: () => widget.onDownload(f, folder),
                    icon: const Icon(Icons.download),
                    label: const Text('To server'),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
