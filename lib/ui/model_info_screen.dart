import 'dart:convert';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// Finds "org/repo" in a Hugging Face URL, or null.
String? hfRepoFrom(String? url) {
  if (url == null) return null;
  final m = RegExp(r'huggingface\.co/(?!api/)([\w.\-]+/[\w.\-]+)').firstMatch(url);
  return m?.group(1);
}

/// Model details inside the app: stats, files and the full model card.
class ModelInfoScreen extends StatefulWidget {
  const ModelInfoScreen({super.key, required this.repo, this.title});
  final String repo;
  final String? title;

  @override
  State<ModelInfoScreen> createState() => _ModelInfoScreenState();
}

class _ModelInfoScreenState extends State<ModelInfoScreen> {
  Map<String, dynamic>? _info;
  String? _card;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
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
                      for (final f in files)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.insert_drive_file_outlined),
                          title: Text('${f['rfilename']}'),
                          trailing: Text(_size(((f['lfs'] as Map?)?['size'] ?? f['size'] ?? 0) as num)),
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
