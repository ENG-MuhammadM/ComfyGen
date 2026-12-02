import 'dart:async';
import 'dart:convert';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/model_store.dart';

/// Finds "org/repo" in a Hugging Face URL, or null.
String? hfRepoFrom(String? url) {
  if (url == null) return null;
  final m = RegExp(r'huggingface\.co/(?!api/)([\w.\-]+/[\w.\-]+)').firstMatch(url);
  return m?.group(1);
}

/// Model details inside the app: stats, files and the full model card.
class ModelInfoScreen extends StatefulWidget {
  const ModelInfoScreen({super.key, required this.repo, this.title, this.controller});
  final String repo;
  final AppController? controller;
  final String? title;

  @override
  State<ModelInfoScreen> createState() => _ModelInfoScreenState();
}

class _ModelInfoScreenState extends State<ModelInfoScreen> {
  Map<String, dynamic>? _info;
  String? _card;
  String? _error;
  Map<String, Map> _jobs = {}; // file path -> job
  Timer? _poll;
  bool? _hfToken; // null = helper unknown/not installed

  Future<void> _loadHelperStatus() async {
    final ctl = widget.controller;
    if (ctl?.client == null || ctl!.helperKey.isEmpty) return;
    try {
      final (code, body) = await ctl.client!.helper('/comfygen/status', ctl.helperKey);
      if (code == 200 && body is Map && mounted) setState(() => _hfToken = body['hf_token'] == true);
    } catch (_) {}
  }

  static const folders = [
    'checkpoints',
    'diffusion_models',
    'text_encoders',
    'vae',
    'loras',
    'clip_vision',
    'upscale_models',
    'latent_upscale_models',
    'controlnet',
    'model_patches',
    'audio_encoders',
    'embeddings',
  ];

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  String? _helperProblem(int code, dynamic body) {
    if (code == 401) return 'The helper key is wrong. Check it and try again.';
    if (code == 404 || code == 405) {
      return 'The ComfyGen download helper is not installed on the server yet.';
    }
    if (code >= 300) return body is Map && body['error'] != null ? '${body['error']}' : 'Server returned $code';
    return null;
  }

  Future<String?> _askKey() async {
    final c = TextEditingController(text: widget.controller!.helperKey);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Download helper key'),
        content: TextField(
          controller: c,
          autofocus: true,
          obscureText: true,
          decoration: const InputDecoration(helperText: 'The key set in the ComfyGen helper on the server.'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _download(String path) async {
    final ctl = widget.controller!;
    final client = ctl.client;
    if (client == null) return _say('Connect to the server first.');
    if (ctl.helperKey.isEmpty) {
      final k = await _askKey();
      if (k == null || k.trim().isEmpty) return;
      ctl.setHelperKey(k);
      _loadHelperStatus();
    }
    if (!mounted) return;
    String? detected;
    try {
      detected = await detectFolder(widget.repo, path);
    } catch (_) {}
    if (!mounted) return;
    final folder = await showDialog<String>(
      context: context,
      builder: (ctx) {
        String? f = detected;
        return StatefulBuilder(
          builder: (ctx, set) => AlertDialog(
            title: Text('Download ${path.split('/').last}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  detected != null
                      ? 'Detected from the file itself: $detected'
                      : 'No known folder: the app could not recognise this file. Pick one.',
                  style: TextStyle(color: detected != null ? null : Colors.orange),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: f,
                  decoration: const InputDecoration(labelText: 'Server folder (models/…)'),
                  items: [for (final x in folders) DropdownMenuItem(value: x, child: Text(x))],
                  onChanged: (v) => set(() => f = v ?? f),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: f == null ? null : () => Navigator.pop(ctx, f), child: const Text('Download')),
            ],
          ),
        );
      },
    );
    if (folder == null) return;
    try {
      final (code, body) = await client.helper('/comfygen/download', ctl.helperKey, {
        'repo': widget.repo,
        'file': path,
        'folder': folder,
      });
      final problem = _helperProblem(code, body);
      if (problem != null) {
        if (code == 401) ctl.setHelperKey('');
        return _say(problem);
      }
      setState(() => _jobs[path] = body is Map ? body : {'state': 'waiting'});
      _startPolling();
    } catch (e) {
      _say('Could not reach the server: $e');
    }
  }

  void _startPolling() {
    _poll ??= Timer.periodic(const Duration(seconds: 2), (_) async {
      final ctl = widget.controller!;
      try {
        final (code, body) = await ctl.client!.helper('/comfygen/status', ctl.helperKey);
        if (code != 200 || body is! Map || !mounted) return;
        final byId = {for (final j in (body['jobs'] as List? ?? const []).whereType<Map>()) j['id']: j};
        final next = <String, Map>{};
        _jobs.forEach((path, j) => next[path] = byId[j['id']] ?? j);
        setState(() => _jobs = next);
        if (next.values.every((j) => j['state'] == 'done' || j['state'] == 'failed')) {
          _poll?.cancel();
          _poll = null;
          if (next.values.any((j) => j['state'] == 'done')) ctl.connect();
        }
      } catch (_) {}
    });
  }

  Widget _fileTrailing(String path, String size) {
    final j = _jobs[path];
    if (widget.controller == null) return Text(size);
    if (j == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(size),
          const SizedBox(width: 8),
          if (path.endsWith('.safetensors'))
            IconButton(
              tooltip: 'Download to server',
              icon: const Icon(Icons.cloud_download_outlined),
              onPressed: () => _download(path),
            ),
        ],
      );
    }
    final state = '${j['state']}';
    if (state == 'done') return const Chip(avatar: Icon(Icons.check, size: 16), label: Text('On server'));
    if (state == 'failed') {
      return Tooltip(
        message: friendlyDownloadError('${j['error'] ?? ''}'),
        child: TextButton.icon(
          onPressed: () => _download(path),
          icon: const Icon(Icons.error_outline),
          label: const Text('Failed, retry'),
        ),
      );
    }
    final total = (j['total'] as num?) ?? 0;
    final done = (j['done'] as num?) ?? 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 120, child: LinearProgressIndicator(value: total > 0 ? done / total : null)),
        IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: () async {
            final ctl = widget.controller!;
            await ctl.client?.helper('/comfygen/cancel', ctl.helperKey, {'id': j['id']});
          },
        ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
    _loadHelperStatus();
  }

  Future<void> _load() async {
    try {
      final res = await http
          .get(Uri.parse('https://huggingface.co/api/models/${widget.repo}?blobs=true'))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) throw Exception('Hugging Face returned ${res.statusCode}');
      final info = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      setState(() => _info = info);
      final card = await http
          .get(Uri.parse('https://huggingface.co/${widget.repo}/raw/main/README.md'))
          .timeout(const Duration(seconds: 20));
      if (card.statusCode == 200) {
        var text = utf8.decode(card.bodyBytes);
        // Drop the YAML header; its fields are shown above.
        text = text.replaceFirst(RegExp(r'^---\n[\s\S]*?\n---\n'), '');
        setState(() => _card = text);
      } else {
        setState(() => _card = '');
      }
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  String _size(num b) => b >= 1 << 30 ? '${(b / (1 << 30)).toStringAsFixed(1)} GB' : '${(b / (1 << 20)).round()} MB';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final i = _info;
    final card = (i?['cardData'] as Map?) ?? const {};
    final license = card['license_name'] ?? card['license'] ?? i?['license'];
    final tags = ((i?['tags'] as List?) ?? const []).map((e) => '$e').where((t) => !t.contains(':')).toList();
    final files = ((i?['siblings'] as List?) ?? const [])
        .whereType<Map>()
        .where((f) => RegExp(r'\.(safetensors|gguf|sft|ckpt|pth|bin)$').hasMatch('${f['rfilename']}'))
        .where((f) => !RegExp(r'-\d{5}-of-\d{5}\.').hasMatch('${f['rfilename']}'))
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? widget.repo)),
      body: _error != null
          ? Center(
              child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            )
          : i == null
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    SelectableText(widget.repo, style: theme.textTheme.headlineSmall),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Chip(
                          avatar: const Icon(Icons.download, size: 16),
                          label: Text('${i['downloads'] ?? 0} downloads'),
                        ),
                        Chip(
                          avatar: const Icon(Icons.favorite_border, size: 16),
                          label: Text('${i['likes'] ?? 0} likes'),
                        ),
                        if (i['pipeline_tag'] != null) Chip(label: Text('${i['pipeline_tag']}')),
                        if (license != null)
                          Chip(avatar: const Icon(Icons.gavel, size: 16), label: Text('License: $license')),
                        if (i['gated'] != null && i['gated'] != false)
                          const Chip(
                            avatar: Icon(Icons.lock_outline, size: 16),
                            label: Text('Gated: needs sign-in/approval'),
                          ),
                        if (i['lastModified'] != null)
                          Chip(label: Text('Updated ${'${i['lastModified']}'.split('T').first}')),
                      ],
                    ),
                    if (i['gated'] != null && i['gated'] != false)
                      Card(
                        color: Colors.orange.withValues(alpha: 0.12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            'This model is gated. To download it to the server:\n'
                            '1. Sign in on huggingface.co and accept this model\'s terms on its page.\n'
                            '2. Your Hugging Face token must be on the server. '
                            '${_hfToken == null
                                ? 'Server token status: unknown (helper not reachable yet).'
                                : _hfToken!
                                ? 'Server token: found ✓'
                                : 'Server token: NOT found. Add your token file to the helper on the server.'}',
                          ),
                        ),
                      ),
                    if (_hfToken != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _hfToken! ? 'Hugging Face token on server: yes' : 'Hugging Face token on server: no',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final t in tags.take(30)) Chip(label: Text(t), visualDensity: VisualDensity.compact),
                        ],
                      ),
                    ],
                    if (files.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text('Model files', style: theme.textTheme.titleMedium),
                      if (((i['siblings'] as List?) ?? const []).any(
                        (f) => RegExp(r'-\d{5}-of-\d{5}\.').hasMatch('${(f as Map)['rfilename']}'),
                      ))
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text(
                            'The main model in this repo is split into parts. ComfyUI can\'t load split files, '
                            'so those parts are hidden here.',
                            style: TextStyle(color: Colors.orange),
                          ),
                        ),
                      for (final f in files)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.insert_drive_file_outlined),
                          title: Text('${f['rfilename']}'),
                          trailing: _fileTrailing(
                            '${f['rfilename']}',
                            _size(((f['lfs'] as Map?)?['size'] ?? f['size'] ?? 0) as num),
                          ),
                        ),
                    ],
                    const Divider(height: 32),
                    if (_card == null)
                      const LinearProgressIndicator()
                    else if (_card!.trim().isEmpty)
                      const Text('This model has no description.')
                    else
                      MarkdownBody(
                        data: _card!,
                        selectable: true,
                        imageBuilder: (uri, title, alt) {
                          final url = uri.hasScheme
                              ? uri.toString()
                              : 'https://huggingface.co/${widget.repo}/resolve/main/${uri.toString()}';
                          return Image.network(url, errorBuilder: (_, _, _) => Text(alt ?? ''));
                        },
                      ),
                  ],
                ),
              ),
            ),
    );
  }
}
