import 'dart:math';

import 'recipes.dart' show recipes;

Iterable<(String, String)> get recipesForLabel => recipes.map((r) => (r.modelId, r.label));

/// Picture shape offered in the UI.
/// Aspect ratios, like ComfyUI's Resolution Selector.
enum AspectChoice {
  square(1, 1, '1:1 (Square)'),
  portraitPhoto(2, 3, '2:3 (Portrait Photo)'),
  photo(3, 2, '3:2 (Photo)'),
  portraitStandard(3, 4, '3:4 (Portrait Standard)'),
  standard(4, 3, '4:3 (Standard)'),
  portraitWide(9, 16, '9:16 (Portrait Widescreen)'),
  widescreen(16, 9, '16:9 (Widescreen)'),
  ultrawide(21, 9, '21:9 (Ultrawide)');

  const AspectChoice(this.w, this.h, this.label);
  final int w;
  final int h;
  final String label;

  /// Width and height for [megapixels], rounded to [multiple].
  (int, int) size(double megapixels, {int multiple = 32}) {
    final pixels = megapixels * 1024 * 1024;
    final width = sqrt(pixels * w / h);
    final height = width * h / w;
    int round(double v) => max(multiple, (v / multiple).round() * multiple);
    return (round(width), round(height));
  }
}

/// Sensible sampler settings for a model family, guessed from its file name.
class ModelPreset {
  const ModelPreset({
    required this.family,
    required this.baseSize,
    required this.steps,
    required this.cfg,
    required this.sampler,
    required this.scheduler,
  });

  final String family;
  final int baseSize; // 512 for SD1.x, 1024 for SDXL / Flux / SD3
  final int steps;
  final double cfg;
  final String sampler;
  final String scheduler;

  /// Width and height for the chosen shape (multiples of 64).
  (int, int) sizeFor(AspectChoice aspect, [double? megapixels]) =>
      aspect.size(megapixels ?? baseSize * baseSize / (1024 * 1024), multiple: 64);

  static ModelPreset forCheckpoint(String name) {
    final n = name.toLowerCase();
    bool has(List<String> keys) => keys.any(n.contains);

    if (has(['flux'])) {
      final fast = has(['schnell']);
      return ModelPreset(
        family: fast ? 'Flux Schnell' : 'Flux',
        baseSize: 1024,
        steps: fast ? 4 : 20,
        cfg: 1.0,
        sampler: 'euler',
        scheduler: 'simple',
      );
    }
    if (has(['turbo', 'lightning', 'hyper', 'lcm'])) {
      final xl = has(['xl', 'pony', 'illustrious', 'vega', 'ssd-1b', 'ssd_1b']);
      return ModelPreset(
        family: 'Fast (turbo/lightning)',
        baseSize: xl ? 1024 : 512,
        steps: 6,
        cfg: 1.5,
        sampler: has(['lcm']) ? 'lcm' : 'euler',
        scheduler: 'sgm_uniform',
      );
    }
    if (has(['sd3', 'sd_3', 'sd35', 'sd3.5'])) {
      return const ModelPreset(
        family: 'SD 3.x',
        baseSize: 1024,
        steps: 28,
        cfg: 4.5,
        sampler: 'euler',
        scheduler: 'sgm_uniform',
      );
    }
    if (has([
      'xl',
      'pony',
      'illustrious',
      'noob',
      'juggernaut',
      'animagine',
      'playground',
      'vega',
      'ssd-1b',
      'ssd_1b',
    ])) {
      return const ModelPreset(
        family: 'SDXL',
        baseSize: 1024,
        steps: 25,
        cfg: 6.0,
        sampler: 'dpmpp_2m',
        scheduler: 'karras',
      );
    }
    return const ModelPreset(
      family: 'SD 1.5',
      baseSize: 512,
      steps: 25,
      cfg: 7.0,
      sampler: 'dpmpp_2m',
      scheduler: 'karras',
    );
  }
}

/// Everything the user can set for one generation.
class GenerationRequest {
  GenerationRequest({
    required this.checkpoint,
    required this.prompt,
    this.negative = '',
    this.aspect = AspectChoice.square,
    this.megapixels,
    this.steps,
    this.cfg,
    int? seed,
    this.batchSize = 1,
    this.vae = 'auto',
  }) : seed = seed ?? randomSeed();

  final String checkpoint;
  final String prompt;
  final String negative;
  final AspectChoice aspect;
  final double? megapixels;
  final int? steps; // null = preset default
  final double? cfg; // null = preset default
  final int seed;
  final int batchSize;
  final String vae; // 'auto', 'builtin', or a file from models/vae

  static final _rng = Random.secure();
  static int randomSeed() => _rng.nextInt(1 << 32) * 1000 + _rng.nextInt(1000);
}

/// Builds the standard ComfyUI text-to-image graph (API format).
///
/// [samplers] / [schedulers] are the names the server supports; when the
/// preset's choice is missing we fall back to something that exists.
/// Prefix used in the model list for models from models/diffusion_models (or unet).
const unetPrefix = 'unet:';

/// Other model files on the server that a workflow may need.
class ServerAssets {
  const ServerAssets({this.vaes = const [], this.textEncoders = const []});
  final List<String> vaes;
  final List<String> textEncoders;
}

String? _find(List<String> files, List<String> keys) {
  for (final k in keys) {
    for (final f in files) {
      if (f.toLowerCase().contains(k)) return f;
    }
  }
  return null;
}

/// Chooses a VAE file for a checkpoint, or null to use the one inside it.
String? resolveVae(GenerationRequest r, ModelPreset preset, List<String> vaes) {
  if (r.vae == 'builtin') return null;
  if (r.vae != 'auto') return vaes.contains(r.vae) ? r.vae : null;
  switch (preset.family) {
    case 'SDXL':
      return _find(vaes, [
        'sdxl-vae-fp16-fix',
        'sdxl_vae_fp16',
        'fp16-fix',
        'fp16_fix',
        'sdxl_vae',
        'sdxl',
        'xl_vae',
        'xlvae',
      ]);
    case 'SD 1.5':
      return _find(vaes, ['ft-mse', 'ft_mse', '840000', 'vae-ft', 'sd15', 'sd-1.5']);
    case 'Fast (turbo/lightning)':
      return preset.baseSize >= 1024 ? _find(vaes, ['fp16-fix', 'fp16_fix', 'sdxl_vae']) : null;
    default:
      return null;
  }
}

/// Builds the standard ComfyUI text-to-image graph (API format).
///
/// [samplers] / [schedulers] are the names the server supports; when the
/// preset's choice is missing we fall back to something that exists.
Map<String, dynamic> buildTxt2ImgWorkflow(
  GenerationRequest r, {
  List<String> samplers = const [],
  List<String> schedulers = const [],
  ServerAssets assets = const ServerAssets(),
}) {
  if (r.checkpoint.startsWith(unetPrefix)) {
    return _buildFluxUnet(r, samplers: samplers, schedulers: schedulers, assets: assets);
  }
  final preset = ModelPreset.forCheckpoint(r.checkpoint);
  final (w, h) = preset.sizeFor(r.aspect, r.megapixels);
  final vaeFile = resolveVae(r, preset, assets.vaes);

  String pick(String wanted, List<String> available, String fallback) {
    if (available.isEmpty || available.contains(wanted)) return wanted;
    if (available.contains(fallback)) return fallback;
    return available.first;
  }

  return {
    '4': {
      'class_type': 'CheckpointLoaderSimple',
      'inputs': {'ckpt_name': r.checkpoint},
    },
    if (vaeFile != null)
      '10': {
        'class_type': 'VAELoader',
        'inputs': {'vae_name': vaeFile},
      },
    '6': {
      'class_type': 'CLIPTextEncode',
      'inputs': {
        'text': r.prompt,
        'clip': ['4', 1],
      },
    },
    '7': {
      'class_type': 'CLIPTextEncode',
      'inputs': {
        'text': r.negative,
        'clip': ['4', 1],
      },
    },
    '5': {
      'class_type': 'EmptyLatentImage',
      'inputs': {'width': w, 'height': h, 'batch_size': r.batchSize},
    },
    '3': {
      'class_type': 'KSampler',
      'inputs': {
        'seed': r.seed,
        'steps': r.steps ?? preset.steps,
        'cfg': r.cfg ?? preset.cfg,
        'sampler_name': pick(preset.sampler, samplers, 'euler'),
        'scheduler': pick(preset.scheduler, schedulers, 'normal'),
        'denoise': 1.0,
        'model': ['4', 0],
        'positive': ['6', 0],
        'negative': ['7', 0],
        'latent_image': ['5', 0],
      },
    },
    '8': {
      'class_type': 'VAEDecode',
      'inputs': {
        'samples': ['3', 0],
        'vae': vaeFile != null ? ['10', 0] : ['4', 2],
      },
    },
    '9': {
      'class_type': 'SaveImage',
      'inputs': {
        'filename_prefix': 'ComfyGen',
        'images': ['8', 0],
      },
    },
  };
}

/// Flux from separate files: diffusion model + CLIP-L + T5 + ae VAE.
Map<String, dynamic> _buildFluxUnet(
  GenerationRequest r, {
  required List<String> samplers,
  required List<String> schedulers,
  required ServerAssets assets,
}) {
  final unet = r.checkpoint.substring(unetPrefix.length);
  final preset = ModelPreset.forCheckpoint(unet.toLowerCase().contains('flux') ? unet : 'flux $unet');
  final (w, h) = preset.sizeFor(r.aspect, r.megapixels);
  final clipL = _find(assets.textEncoders, ['clip_l']);
  final t5 = _find(assets.textEncoders, ['t5xxl_fp8', 't5xxl', 't5']);
  final vae = r.vae != 'auto' && r.vae != 'builtin' && assets.vaes.contains(r.vae)
      ? r.vae
      : _find(assets.vaes, ['ae.', 'flux', 'ae_']);
  final missing = [
    if (clipL == null) 'clip_l.safetensors (models/text_encoders)',
    if (t5 == null) 't5xxl (models/text_encoders)',
    if (vae == null) 'ae.safetensors (models/vae)',
  ];
  if (missing.isNotEmpty) {
    throw WorkflowFormatException('This Flux model needs: ${missing.join(', ')}');
  }
  return {
    '12': {
      'class_type': 'UNETLoader',
      'inputs': {'unet_name': unet, 'weight_dtype': 'default'},
    },
    '11': {
      'class_type': 'DualCLIPLoader',
      'inputs': {'clip_name1': clipL, 'clip_name2': t5, 'type': 'flux'},
    },
    '10': {
      'class_type': 'VAELoader',
      'inputs': {'vae_name': vae},
    },
    '6': {
      'class_type': 'CLIPTextEncode',
      'inputs': {
        'text': r.prompt,
        'clip': ['11', 0],
      },
    },
    '26': {
      'class_type': 'FluxGuidance',
      'inputs': {
        'guidance': r.cfg ?? 3.5,
        'conditioning': ['6', 0],
      },
    },
    '7': {
      'class_type': 'CLIPTextEncode',
      'inputs': {
        'text': '',
        'clip': ['11', 0],
      },
    },
    '5': {
      'class_type': 'EmptySD3LatentImage',
      'inputs': {'width': w, 'height': h, 'batch_size': r.batchSize},
    },
    '3': {
      'class_type': 'KSampler',
      'inputs': {
        'seed': r.seed,
        'steps': r.steps ?? preset.steps,
        'cfg': 1.0,
        'sampler_name': 'euler',
        'scheduler': schedulers.isEmpty || schedulers.contains('simple') ? 'simple' : 'normal',
        'denoise': 1.0,
        'model': ['12', 0],
        'positive': ['26', 0],
        'negative': ['7', 0],
        'latent_image': ['5', 0],
      },
    },
    '8': {
      'class_type': 'VAEDecode',
      'inputs': {
        'samples': ['3', 0],
        'vae': ['10', 0],
      },
    },
    '9': {
      'class_type': 'SaveImage',
      'inputs': {
        'filename_prefix': 'ComfyGen',
        'images': ['8', 0],
      },
    },
  };
}

/// Short label for the model list.
String modelLabel(String id) {
  if (id.startsWith('recipe:')) {
    for (final r in recipesForLabel) {
      if (r.$1 == id) return r.$2;
    }
  }
  final raw = id.startsWith(unetPrefix) ? id.substring(unetPrefix.length) : id;
  final name = raw.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.(safetensors|ckpt|gguf|pt|pth|sft)$'), '');
  final family = id.startsWith(unetPrefix) ? 'Flux' : ModelPreset.forCheckpoint(raw).family;
  return '$name  ·  $family';
}

class WorkflowFormatException implements Exception {
  WorkflowFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Checks that [wf] is an API-format workflow ("Export (API)" in ComfyUI).
void validateApiWorkflow(Object? wf) {
  if (wf is! Map<String, dynamic>) {
    throw WorkflowFormatException('The workflow must be a JSON object.');
  }
  if (wf.containsKey('nodes') && wf.containsKey('links')) {
    throw WorkflowFormatException(
      'This is the normal (UI) workflow file. In ComfyUI use '
      'Workflow → Export (API) and paste that file instead.',
    );
  }
  final nodes = wf.values.whereType<Map>().where((n) => n['class_type'] is String);
  if (nodes.isEmpty) {
    throw WorkflowFormatException('No ComfyUI nodes found in this JSON.');
  }
  if (findPositiveTextNode(wf) == null) {
    throw WorkflowFormatException('Could not find a text prompt node (e.g. CLIPTextEncode) to put your prompt in.');
  }
}

bool _isLink(Object? v) => v is List && v.length == 2 && v[0] is String && v[1] is num;

bool _hasText(Map node) {
  final inputs = node['inputs'];
  if (inputs is! Map) return false;
  return inputs['text'] is String || inputs['text_g'] is String || inputs['prompt'] is String;
}

/// Finds the node id that holds the positive prompt text in a custom workflow.
String? findPositiveTextNode(Map<String, dynamic> wf) {
  String? trace(String id, int depth) {
    if (depth > 8) return null;
    final node = wf[id];
    if (node is! Map) return null;
    if (_hasText(node)) return id;
    final inputs = node['inputs'];
    if (inputs is! Map) return null;
    // Follow the "positive" branch, never the negative one.
    const preferred = ['positive', 'conditioning', 'guider', 'cond', 'conditioning_1'];
    for (final key in preferred) {
      final v = inputs[key];
      if (_isLink(v)) {
        final found = trace(v[0] as String, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  // Start from sampler-like nodes.
  for (final entry in wf.entries) {
    final node = entry.value;
    if (node is! Map) continue;
    final type = '${node['class_type']}';
    if (type.contains('Sampler') || type.contains('Guider')) {
      final found = trace(entry.key, 0);
      if (found != null) return found;
    }
  }
  // Fallback: first text-encode node whose title doesn't say "negative".
  for (final entry in wf.entries) {
    final node = entry.value;
    if (node is! Map || !_hasText(node)) continue;
    final title = '${(node['_meta'] as Map?)?['title'] ?? ''}'.toLowerCase();
    if (!title.contains('negative')) return entry.key;
  }
  return null;
}

/// Returns a copy of a user-provided API workflow with the prompt inserted and
/// every seed randomized.
Map<String, dynamic> patchCustomWorkflow(Map<String, dynamic> wf, {required String prompt, int? seed}) {
  final copy = _deepCopy(wf) as Map<String, dynamic>;
  final textId = findPositiveTextNode(copy);
  if (textId == null) {
    throw WorkflowFormatException('No prompt node found in the custom workflow.');
  }
  final inputs = (copy[textId] as Map)['inputs'] as Map;
  for (final key in ['text', 'text_g', 'text_l', 'prompt']) {
    if (inputs[key] is String) inputs[key] = prompt;
  }
  final s = seed ?? GenerationRequest.randomSeed();
  for (final node in copy.values) {
    if (node is! Map) continue;
    final ins = node['inputs'];
    if (ins is! Map) continue;
    for (final key in ['seed', 'noise_seed']) {
      if (ins[key] is num) ins[key] = s;
    }
  }
  return copy;
}

Object? _deepCopy(Object? v) {
  if (v is Map) return v.map((k, val) => MapEntry('$k', _deepCopy(val)));
  if (v is List) return v.map(_deepCopy).toList();
  return v;
}

/// False for files in the checkpoints folder that can't make images
/// (segmentation, upscalers, detectors, controlnets, video, audio...).
bool isImageGenerationModel(String name) {
  final n = name.toLowerCase();
  // Short names must stand alone (so "samaritan" is fine but "sam3" is not).
  const words = ['sam', 'sam2', 'sam3', 'svd', 'wan', 'ltx', 'vae', 'yolo', 'face', 'depth', 'audio', 'video'];
  const parts = [
    'segment',
    'upscale',
    'esrgan',
    'controlnet',
    'clip_vision',
    'clipvision',
    'ip-adapter',
    'ipadapter',
    'inpaint',
    'refiner',
    'stable_audio',
    'ace_step',
    'gfpgan',
    'codeformer',
    'yolov',
  ];
  if (parts.any(n.contains)) return false;
  return !words.any((w) => RegExp('(^|[^a-z])$w(\\d|[^a-z0-9]|\$)').hasMatch(n));
}
