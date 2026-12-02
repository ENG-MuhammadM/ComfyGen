import 'dart:typed_data';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'comfy_client.dart';
import 'recipes.dart';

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
  RemoteRepo({
    required this.id,
    required this.downloads,
    required this.likes,
    this.lastModified,
    this.pipelineTag,
    this.tags = const [],
    this.gated = false,
    this.files = const [],
  });
  final String id;
  final int downloads;
  final int likes;
  final DateTime? lastModified;
  final String? pipelineTag;
  final List<String> tags;
  final bool gated;

  /// File paths in the repo (from the search listing).
  final List<String> files;

  String get category => trendingCategory(this);
  String get family => modelFamily('$id ${tags.join(' ')}');

  /// Orange notes shown on the tile.
  List<String> get notes => [
    if (gated) 'Needs approval on Hugging Face before it can download',
    if (category == 'LoRAs' && family != 'Other') 'LoRA for $family',
  ];
}

/// Trending categories, in display order.
const trendingCategories = [
  'Image models',
  'Image editing',
  'Text to video',
  'Image to video',
  'Upscalers',
  'LoRAs',
  'Text encoders',
  'VAEs',
  'Other',
  'Not ready for ComfyUI',
];

final _shard = RegExp(r'-\d{5}-of-\d{5}\.');

/// Single-file weights ComfyUI can load directly.
List<String> comfyFiles(List<String> files) =>
    files.where((f) => f.endsWith('.safetensors') && !_shard.hasMatch(f)).toList();

String trendingCategory(RemoteRepo r) {
  final t = '${r.id} ${r.tags.join(' ')}'.toLowerCase();
  final pipe = r.pipelineTag ?? '';
  if (r.files.isNotEmpty && comfyFiles(r.files).isEmpty) return 'Not ready for ComfyUI';
  if (t.contains('lora') || r.tags.contains('lora')) return 'LoRAs';
  if (t.contains('upscal') || t.contains('esrgan') || t.contains('super-resolution')) return 'Upscalers';
  if (pipe == 'image-to-video' || t.contains('i2v')) return 'Image to video';
  if (pipe == 'text-to-video' || t.contains('t2v') || t.contains('video')) return 'Text to video';
  if (pipe == 'image-to-image' || t.contains('edit') || t.contains('kontext')) return 'Image editing';
  if (pipe == 'text-to-image' || t.contains('diffusion')) return 'Image models';
  if (t.contains('text_encoder') || t.contains('t5xxl') || t.contains('umt5') || pipe == 'feature-extraction') {
    return 'Text encoders';
  }
  if (RegExp(r'(^|[/_\- ])vae').hasMatch(t)) return 'VAEs';
  return 'Other';
}

String modelFamily(String text) {
  final t = text.toLowerCase();
  const fams = [
    ('flux.2', 'Flux 2'),
    ('flux2', 'Flux 2'),
    ('flux', 'Flux'),
    ('wan2.2', 'Wan 2.2'),
    ('wan2.1', 'Wan 2.1'),
    ('wan', 'Wan'),
    ('ltx', 'LTX Video'),
    ('hunyuan', 'Hunyuan'),
    ('qwen', 'Qwen Image'),
    ('z-image', 'Z-Image'),
    ('sdxl', 'SDXL'),
    ('sd3', 'SD 3'),
    ('stable-diffusion-3', 'SD 3'),
    ('sd1.5', 'SD 1.5'),
    ('sd15', 'SD 1.5'),
    ('hidream', 'HiDream'),
    ('cosmos', 'Cosmos'),
    ('chroma', 'Chroma'),
    ('minimax', 'MiniMax'),
    ('pony', 'Pony'),
    ('illustrious', 'Illustrious'),
    ('lumina', 'Lumina'),
  ];
  for (final (k, v) in fams) {
    if (t.contains(k)) return v;
  }
  return 'Other';
}

/// Picks the ComfyUI folder from a safetensors header (tensor names), or null if unknown.
String? folderFromTensorNames(Iterable<String> keys) {
  final k = keys.where((x) => x != '__metadata__').toList();
  if (k.isEmpty) return null;
  bool any(String s) => k.any((x) => x.contains(s));
  if (any('lora_') || any('.lora.') || any('lora_A') || any('lora_down')) return 'loras';
  if (any('model.diffusion_model.') && (any('first_stage_model.') || any('cond_stage_model.') || any('conditioner.'))) {
    return 'checkpoints';
  }
  if (any('first_stage_model.') ||
      k.every((x) => x.startsWith('encoder.') || x.startsWith('decoder.') || x.contains('quant_conv'))) {
    return 'vae';
  }
  if (any('vision_model.') && !any('text_model.')) return 'clip_vision';
  if (any('text_model.') ||
      any('encoder.block.') ||
      any('shared.weight') ||
      any('model.layers.') ||
      any('embed_tokens')) {
    return 'text_encoders';
  }
  if (any('controlnet') || any('input_hint_block')) return 'controlnet';
  if (any('double_blocks.') ||
      any('single_blocks.') ||
      any('transformer_blocks.') ||
      any('blocks.0.') ||
      any('joint_blocks.') ||
      any('model.diffusion_model.') ||
      any('layers.0.')) {
    return 'diffusion_models';
  }
  if (any('conv_first') || any('body.0.') || any('model.0.weight')) return 'upscale_models';
  return null;
}

/// Reads only the header of a safetensors file on Hugging Face and guesses its folder.
Future<String?> detectFolder(String repo, String path, {http.Client? client}) async {
  final c = client ?? http.Client();
  final url = Uri.parse('https://huggingface.co/$repo/resolve/main/$path');
  final head = await c.get(url, headers: {'Range': 'bytes=0-7'}).timeout(const Duration(seconds: 20));
  if (head.statusCode != 206 && head.statusCode != 200) return null;
  if (head.bodyBytes.length < 8) return null;
  final len = ByteData.sublistView(Uint8List.fromList(head.bodyBytes.sublist(0, 8))).getUint64(0, Endian.little);
  if (len <= 0 || len > 100 << 20) return null;
  final body = await c.get(url, headers: {'Range': 'bytes=8-${7 + len}'}).timeout(const Duration(seconds: 60));
  if (body.statusCode != 206 && body.statusCode != 200) return null;
  final bytes = body.bodyBytes.length > len ? body.bodyBytes.sublist(8, 8 + len) : body.bodyBytes;
  final json = jsonDecode(utf8.decode(bytes));
  if (json is! Map) return null;
  return folderFromTensorNames(json.keys.cast<String>());
}

/// Turns a raw download failure into a sentence a person can act on.
String friendlyDownloadError(String raw) {
  final r = raw.toLowerCase();
  if (r.contains('404') || r.contains('not found')) {
    return 'The download link is dead (the file is no longer at that address).';
  }
  if (r.contains('401') ||
      r.contains('403') ||
      r.contains('gated') ||
      r.contains('unauthorized') ||
      r.contains('forbidden')) {
    return 'Hugging Face refused the download: this model needs sign-in or approval.';
  }
  if (r.contains('timeout') || r.contains('timed out')) return 'The download timed out. Try again.';
  return raw;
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
      'full': 'true',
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
          pipelineTag: m['pipeline_tag'] as String?,
          tags: [for (final t in (m['tags'] as List? ?? const [])) '$t'],
          gated: m['gated'] != null && m['gated'] != false,
          files: [for (final f in (m['siblings'] as List? ?? const []).whereType<Map>()) '${f['rfilename']}'],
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

// ---------------------------------------------------------------------------
// Categories, "on server" detection and required companion files.
// Same rules as the Mac app.

const _keptTypes = {
  'checkpoint',
  'diffusion_model',
  'unclip',
  'lora',
  'vae',
  'clip',
  'clip_vision',
  'upscale',
  'framepacki2v',
};

const _defaultFolder = {
  'checkpoint': 'checkpoints',
  'unclip': 'checkpoints',
  'diffusion_model': 'diffusion_models',
  'framepacki2v': 'diffusion_models',
  'lora': 'loras',
  'vae': 'vae',
  'clip': 'text_encoders',
  'clip_vision': 'clip_vision',
  'upscale': 'upscale_models',
};

extension CatalogModelInfo on CatalogModel {
  String get typeLc => type.toLowerCase();

  bool get keep =>
      _keptTypes.contains(typeLc) && (filename.toLowerCase().endsWith('.safetensors') || typeLc == 'upscale');

  /// Top-level models folder and sub-path inside it.
  (String, String) get location {
    if (savePath.isEmpty || savePath == 'default') return (_defaultFolder[typeLc] ?? 'checkpoints', '');
    final parts = savePath.replaceAll('\\', '/').split('/');
    var folder = parts.first;
    if (folder == 'clip') folder = 'text_encoders';
    if (folder == 'unet') folder = 'diffusion_models';
    return (folder, parts.skip(1).join('/'));
  }

  String get category {
    switch (typeLc) {
      case 'lora':
        return 'LoRAs';
      case 'vae':
        return 'VAEs';
      case 'clip':
        return 'Text encoders';
      case 'clip_vision':
        return 'Vision encoders';
      case 'upscale':
        return 'Upscalers';
    }
    final b = base.toLowerCase();
    final f = filename.toLowerCase();
    bool any(List<String> keys, String s) => keys.any(s.contains);
    if (any(['supir', 'upscale'], b) || any(['supir'], f)) return 'Upscalers';
    if (any(['lotus', 'depth-fm'], b)) return 'Other';
    if (any(['qwen-image-edit', 'omnigen2', 'lbm'], b) || savePath.toLowerCase().contains('inpaint')) {
      return 'Image editing';
    }
    if (b.startsWith('ltx') || any(['ti2v'], b) || any(['ti2v'], f)) return 'Text or image to video';
    if (any(['svd', 'dynamicrafter', 'tooncrafter', 'motionctrl', 'framepack'], b) ||
        any(['i2v', 'image_to_video', 'video2world'], f)) {
      return 'Image to video';
    }
    if (b.startsWith('wan') ||
        b.startsWith('hunyuan video') ||
        b.startsWith('hunyuanvideo') ||
        b.startsWith('cosmos')) {
      return 'Text to video';
    }
    return 'Image models';
  }

  String get section => base.isEmpty ? 'Other' : base;

  /// Main models the app can't generate with yet (no tested setup and not a plain SD checkpoint).
  bool get noReadySetup {
    if (!const {'checkpoint', 'diffusion_model', 'unclip'}.contains(typeLc)) return false;
    final f = filename.toLowerCase();
    if (recipes.any((r) => r.requires.any((x) => x.toLowerCase().endsWith(':$f')))) return false;
    if (typeLc == 'unclip') return true;
    final b = base.toLowerCase();
    if (typeLc == 'checkpoint') {
      // Plain SD 1.x / SDXL / SD3 checkpoints work with the built-in setup.
      return !(b.contains('sd1') ||
          b.contains('sdxl') ||
          b.contains('sd3') ||
          b.contains('sd 1') ||
          b.contains('sd-xl') ||
          f.contains('xl') ||
          f.contains('v1-5') ||
          f.contains('sd15') ||
          f.contains('vega'));
    }
    // Diffusion models: only Flux-style ones have a built-in setup.
    return !(f.contains('flux') || b.contains('flux'));
  }

  bool onServer(Map<String, List<String>> folders) {
    final (folder, sub) = location;
    final files = folders[folder] ?? const [];
    final want = sub.isEmpty ? filename : '$sub/$filename';
    return files.any((f) => f.replaceAll('\\', '/') == want);
  }
}

const categoryOrder = [
  'Image models',
  'Image editing',
  'Text to video',
  'Image to video',
  'Text or image to video',
  'LoRAs',
  'Text encoders',
  'VAEs',
  'Vision encoders',
  'Upscalers',
  'Other',
];

/// One companion file a model needs.
class Need {
  const Need(this.label, this.any, {this.pick});
  final String label;
  final List<String> any; // server file name prefixes that satisfy it
  final String? pick; // catalog filename (prefix) to offer
}

class Requirements {
  Requirements({this.needs = const [], this.note});
  final List<Need> needs;
  final String? note;
}

Requirements requirementsFor(CatalogModel m) {
  final b = m.base.toLowerCase();
  final f = m.filename.toLowerCase();
  final t = m.typeLc;
  const umt5 = Need('UMT5 text encoder', ['umt5_xxl', 'umt5-xxl'], pick: 'umt5_xxl_fp8_e4m3fn_scaled');
  const t5 = Need('T5-XXL text encoder', ['t5xxl'], pick: 't5xxl_fp8_e4m3fn');
  if (t == 'lora') return Requirements(note: 'Only works with a ${m.base.isEmpty ? 'matching' : m.base} model');
  if (['kolors', 'supir', 'dynamicrafter', 'tooncrafter', 'motionctrl', 'depth-fm', 'lbm'].any(b.contains)) {
    return Requirements(note: 'Needs custom nodes on the server');
  }
  if (t != 'diffusion_model' && t != 'checkpoint' && t != 'unclip' && t != 'framepacki2v') return Requirements();
  if (b.startsWith('flux.1') && t == 'diffusion_model') {
    return Requirements(
      needs: const [
        Need('CLIP-L text encoder', ['clip_l.'], pick: 'clip_l.safetensors'),
        t5,
        Need('FLUX VAE (ae)', ['ae.safetensors'], pick: 'ae.safetensors'),
      ],
    );
  }
  if (b.startsWith('wan2.2') && f.contains('ti2v')) {
    return Requirements(
      needs: const [
        umt5,
        Need('Wan 2.2 VAE', ['wan2.2_vae']),
      ],
    );
  }
  if (b.startsWith('wan')) {
    final needs = <Need>[
      umt5,
      const Need('Wan VAE', ['wan_2.1_vae', 'wan2_1_vae'], pick: 'wan_2.1_vae'),
    ];
    if (f.contains('_noise_')) {
      final partner = f.contains('high_noise')
          ? m.filename.replaceAll('high_noise', 'low_noise')
          : m.filename.replaceAll('low_noise', 'high_noise');
      needs.add(Need('Partner model', [partner], pick: partner));
    } else if (f.contains('_i2v_')) {
      needs.add(const Need('CLIP vision H', ['clip_vision_h'], pick: 'clip_vision_h'));
    }
    return Requirements(needs: needs);
  }
  if (b.startsWith('qwen-image')) {
    return Requirements(
      needs: const [
        Need('Qwen 2.5 VL text encoder', ['qwen_2.5_vl'], pick: 'qwen_2.5_vl_7b_fp8_scaled'),
        Need('Qwen-Image VAE', ['qwen_image_vae'], pick: 'qwen_image_vae'),
      ],
    );
  }
  if (b.startsWith('omnigen2')) {
    return Requirements(
      needs: const [
        Need('Qwen 2.5 VL text encoder', ['qwen_2.5_vl_fp16'], pick: 'qwen_2.5_vl_fp16'),
        Need('VAE (ae)', ['ae.safetensors'], pick: 'ae.safetensors'),
      ],
    );
  }
  if (b.startsWith('hunyuan video') || b.startsWith('hunyuanvideo')) {
    return Requirements(
      needs: [
        const Need('CLIP-L text encoder', ['clip_l.'], pick: 'clip_l.safetensors'),
        const Need('LLaVA-Llama3 text encoder', ['llava_llama3_fp'], pick: 'llava_llama3_fp8_scaled'),
        const Need('Hunyuan Video VAE', ['hunyuan_video_vae'], pick: 'hunyuan_video_vae'),
        if (f.contains('image_to_video'))
          const Need('LLaVA-Llama3 vision', ['llava_llama3_vision'], pick: 'llava_llama3_vision'),
      ],
    );
  }
  if (b.startsWith('ltx-2.5') && t == 'diffusion_model') {
    return Requirements(
      needs: const [
        Need('Gemma text encoder', ['gemma4-12b-with-proj-ltx-2.5'], pick: 'gemma4-12b-with-proj-ltx-2.5'),
        Need('LTX 2.5 video VAE', ['ltx-2.5-video-vae'], pick: 'ltx-2.5-video-vae'),
        Need('LTX 2.5 audio VAE', ['ltx-2.5-audio-vae'], pick: 'ltx-2.5-audio-vae'),
      ],
    );
  }
  if (b.startsWith('ltx-2'))
    return Requirements(
      needs: const [
        Need('Gemma 3 12B text encoder', ['gemma_3_12b']),
      ],
    );
  if (b.startsWith('ltx') && t == 'checkpoint') {
    return Requirements(
      needs: const [
        Need('T5-XXL text encoder', ['t5xxl'], pick: 't5xxl_fp8_e4m3fn_scaled'),
      ],
    );
  }
  if (b.startsWith('cosmos-1.0')) {
    return Requirements(
      needs: const [
        Need('Old T5-XXL text encoder', ['oldt5_xxl']),
        Need('Cosmos VAE', ['cosmos_cv8x8x8'], pick: 'cosmos_cv8x8x8'),
      ],
    );
  }
  if (b.startsWith('pixart-alpha')) {
    return Requirements(
      needs: const [
        t5,
        Need('SD VAE (ft-mse)', ['vae-ft-mse'], pick: 'vae-ft-mse'),
      ],
    );
  }
  if (b.startsWith('pixart-sigma')) {
    return Requirements(
      needs: const [
        t5,
        Need('SDXL VAE', ['sdxl_vae'], pick: 'sdxl_vae'),
      ],
    );
  }
  if (b.contains('stable cascade') || b.contains('stable-cascade')) {
    final partner = f.contains('stage_b') ? 'stage_c' : 'stage_b';
    if (t == 'checkpoint')
      return Requirements(
        needs: [
          Need('Stable Cascade $partner', [partner], pick: partner),
        ],
      );
    return Requirements(
      needs: [
        const Need('Stable Cascade stage A', ['stage_a'], pick: 'stage_a'),
        const Need('Stable Cascade text encoder', ['model.safetensors'], pick: 'model.safetensors'),
        Need('Stable Cascade $partner', [partner], pick: partner),
      ],
    );
  }
  if (f.contains('refiner') && b.contains('sdxl')) {
    return Requirements(
      needs: const [
        Need('SDXL base', ['sd_xl_base'], pick: 'sd_xl_base'),
      ],
    );
  }
  return Requirements();
}

/// Resolution of one [Need] against the server and the catalog.
class NeedStatus {
  NeedStatus(this.need, {required this.onServer, this.offer});
  final Need need;
  final bool onServer;
  final CatalogModel? offer; // null when not on the list
}

List<NeedStatus> resolveNeeds(CatalogModel m, List<CatalogModel> catalog, Set<String> serverNames) {
  final lower = serverNames.map((s) => s.toLowerCase().split('/').last).toSet();
  return [
    for (final n in requirementsFor(m).needs)
      NeedStatus(
        n,
        onServer: lower.any((s) => n.any.any((p) => s.startsWith(p.toLowerCase()))),
        offer: n.pick == null
            ? null
            : catalog.where((c) => c.filename.toLowerCase().startsWith(n.pick!.toLowerCase())).firstOrNull,
      ),
  ];
}
