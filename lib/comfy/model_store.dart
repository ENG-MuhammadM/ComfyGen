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

/// Downloads models onto the ComfyUI server through ComfyUI-Manager's queue.
class ServerDownloader {
  ServerDownloader(this.client);
  final ComfyClient client;

  static const _typeForFolder = {
    'diffusion_models': 'diffusion_model',
    'checkpoints': 'checkpoint',
    'text_encoders': 'text_encoders',
    'vae': 'VAE',
    'loras': 'lora',
    'upscale_models': 'upscale',
    'controlnet': 'controlnet',
  };

  Future<String?> managerVersion() async {
    try {
      final v = await client.getJson('/v2/manager/version');
      return '$v';
    } catch (_) {
      return null;
    }
  }

  /// Queues the download and starts the queue.
  Future<void> download(RemoteModelFile f, String folder) async {
    await client.postJson('/v2/manager/queue/install_model', {
      'name': f.filename,
      'type': _typeForFolder[folder] ?? folder,
      'base': 'other',
      'save_path': folder,
      'url': f.url.toString(),
      'filename': f.filename,
      'description': 'Downloaded with ComfyGen from ${f.repo}',
      'reference': 'https://huggingface.co/${f.repo}',
      'ui_id': 'comfygen-${f.filename}',
    });
    await client.getJson('/v2/manager/queue/start');
  }

  /// Raw queue status from ComfyUI-Manager (total/done/in_progress counts).
  Future<Map<String, dynamic>> status() async {
    final s = await client.getJson('/v2/manager/queue/status');
    return s is Map<String, dynamic> ? s : <String, dynamic>{};
  }
}
