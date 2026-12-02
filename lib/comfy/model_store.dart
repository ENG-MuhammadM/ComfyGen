import 'dart:convert';

import 'package:http/http.dart' as http;

import 'comfy_client.dart';

/// A downloadable model file found on Hugging Face.
class RemoteModelFile {
  RemoteModelFile({required this.repo, required this.path, required this.size});
  final String repo;
  final String path;
  final int size;

  String get filename => path.split('/').last;
  Uri get url => Uri.parse('https://huggingface.co/$repo/resolve/main/$path');
  String get sizeLabel =>
      size >= 1 << 30 ? '${(size / (1 << 30)).toStringAsFixed(1)} GB' : '${(size / (1 << 20)).round()} MB';

  /// ComfyUI models sub-folder this file most likely belongs in.
  String get suggestedFolder => guessFolder(path);
}

class RemoteRepo {
  RemoteRepo({required this.id, required this.downloads, required this.likes, this.lastModified});
  final String id;
  final int downloads;
  final int likes;
  final DateTime? lastModified;
}

/// ComfyUI model folders offered for downloads.
const modelFolders = [
  'diffusion_models',
  'checkpoints',
  'text_encoders',
  'vae',
  'loras',
  'upscale_models',
  'controlnet',
];

String guessFolder(String path) {
  final p = path.toLowerCase();
  if (p.contains('lora')) return 'loras';
  if (p.contains('vae') || p.split('/').last.startsWith('ae.')) return 'vae';
  if (p.contains('text_encoder') ||
      p.contains('clip_') ||
      p.contains('/clip') ||
      p.contains('t5xxl') ||
      p.contains('umt5') ||
      RegExp(r'(^|/)qwen').hasMatch(p)) {
    return 'text_encoders';
  }
  if (p.contains('upscale') || p.contains('esrgan')) return 'upscale_models';
  if (p.contains('controlnet')) return 'controlnet';
  if (p.contains('checkpoint') || p.contains('ckpt')) return 'checkpoints';
  return 'diffusion_models';
}

/// Searches Hugging Face for ComfyUI-ready models.
class ModelSearch {
  ModelSearch({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  /// [query] empty = newest ComfyUI repackaged models from Comfy-Org.
  Future<List<RemoteRepo>> search(String query) async {
    final params = <String, String>{
      'sort': query.trim().isEmpty ? 'lastModified' : 'downloads',
      'direction': '-1',
      'limit': '40',
      'full': 'false',
    };
    if (query.trim().isEmpty) {
      params['author'] = 'Comfy-Org';
    } else {
      params['search'] = query.trim();
    }
    final res = await _http
        .get(Uri.https('huggingface.co', '/api/models', params))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw ComfyException('Hugging Face search failed (${res.statusCode})');
    final list = jsonDecode(res.body) as List;
    return [
      for (final m in list.whereType<Map>())
        RemoteRepo(
          id: '${m['id'] ?? m['modelId']}',
          downloads: (m['downloads'] as num?)?.toInt() ?? 0,
          likes: (m['likes'] as num?)?.toInt() ?? 0,
          lastModified: DateTime.tryParse('${m['lastModified'] ?? ''}'),
        ),
    ];
  }

  /// Model weight files in a repo (.safetensors / .gguf).
  Future<List<RemoteModelFile>> files(String repo) async {
    final res = await _http
        .get(Uri.parse('https://huggingface.co/api/models/$repo/tree/main?recursive=true'))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw ComfyException('Could not list files of $repo (${res.statusCode})');
    final list = jsonDecode(res.body) as List;
    return [
      for (final f in list.whereType<Map>())
        if (f['type'] == 'file' && RegExp(r'\.(safetensors|gguf|sft)$').hasMatch('${f['path']}'))
          RemoteModelFile(
            repo: repo,
            path: '${f['path']}',
            size: ((f['lfs'] as Map?)?['size'] as num? ?? f['size'] as num? ?? 0).toInt(),
          ),
    ]..sort((a, b) => a.path.compareTo(b.path));
  }
}

/// One entry of ComfyUI-Manager's curated model list (the only models it will download).
class CatalogModel {
  CatalogModel(this.raw);
  final Map<String, dynamic> raw;
  String get name => '${raw['name'] ?? raw['filename']}';
  String get type => '${raw['type'] ?? ''}';
  String get base => '${raw['base'] ?? ''}';
  String get filename => '${raw['filename'] ?? ''}';
  String get savePath => '${raw['save_path'] ?? 'default'}';
  String get description => '${raw['description'] ?? ''}';
  String get size => '${raw['size'] ?? ''}';
  bool matches(String q) {
    final t = q.toLowerCase();
    return name.toLowerCase().contains(t) ||
        filename.toLowerCase().contains(t) ||
        base.toLowerCase().contains(t) ||
        type.toLowerCase().contains(t) ||
        description.toLowerCase().contains(t);
  }
}

/// ComfyUI-Manager's public model list.
Future<List<CatalogModel>> fetchManagerCatalog({http.Client? client}) async {
  final c = client ?? http.Client();
  final res = await c
      .get(Uri.parse('https://raw.githubusercontent.com/Comfy-Org/ComfyUI-Manager/main/model-list.json'))
      .timeout(const Duration(seconds: 30));
  if (res.statusCode != 200) throw ComfyException('Could not load the model list (${res.statusCode})');
  final body = jsonDecode(utf8.decode(res.bodyBytes));
  final list = (body is Map ? body['models'] : body) as List? ?? const [];
  return [for (final m in list.whereType<Map>()) CatalogModel(m.cast<String, dynamic>())];
}

/// Downloads catalog models onto the ComfyUI server through ComfyUI-Manager's queue.
class ServerDownloader {
  ServerDownloader(this.client);
  final ComfyClient client;

  /// Queues the download exactly as listed in the catalog, starts the queue,
  /// and returns the ui_id to check with [result].
  Future<String> download(CatalogModel m) async {
    final uiId = 'comfygen-${DateTime.now().millisecondsSinceEpoch}';
    await client.postJson('/v2/manager/queue/install_model', {...m.raw, 'ui_id': uiId, 'client_id': client.clientId});
    await client.postJson('/v2/manager/queue/start', <String, dynamic>{});
    return uiId;
  }

  /// null while still running, "success", or an error message.
  Future<String?> result(String uiId) async {
    final h = await client.getJson('/v2/manager/queue/history?ui_id=$uiId');
    Object? find(Object? v) {
      if (v is Map) {
        if (v['ui_id'] == uiId || v.containsKey('result')) return v;
        for (final x in v.values) {
          final r = find(x);
          if (r != null) return r;
        }
      } else if (v is List) {
        for (final x in v) {
          final r = find(x);
          if (r != null) return r;
        }
      }
      return null;
    }

    final entry = find(h);
    if (entry is! Map) return null;
    final r = entry['result'];
    if (r == null) return null;
    if (r == 'success') return 'success';
    return '${entry['msg'] ?? entry['message'] ?? r}';
  }
}
