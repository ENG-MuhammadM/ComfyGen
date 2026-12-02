import 'dart:math';

/// Picture shape offered in the UI.
enum AspectChoice { square, portrait, landscape }

extension AspectChoiceLabel on AspectChoice {
  String get label => switch (this) {
        AspectChoice.square => 'Square',
        AspectChoice.portrait => 'Tall',
        AspectChoice.landscape => 'Wide',
      };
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
  (int, int) sizeFor(AspectChoice aspect) {
    if (baseSize >= 1024) {
      return switch (aspect) {
        AspectChoice.square => (1024, 1024),
        AspectChoice.portrait => (832, 1216),
        AspectChoice.landscape => (1216, 832),
      };
    }
    return switch (aspect) {
      AspectChoice.square => (512, 512),
      AspectChoice.portrait => (512, 768),
      AspectChoice.landscape => (768, 512),
    };
  }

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
      final xl = has(['xl', 'pony', 'illustrious']);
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
    if (has(['xl', 'pony', 'illustrious', 'noob', 'juggernaut', 'animagine', 'playground'])) {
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
    this.steps,
    this.cfg,
    int? seed,
    this.batchSize = 1,
  }) : seed = seed ?? randomSeed();

  final String checkpoint;
  final String prompt;
  final String negative;
  final AspectChoice aspect;
  final int? steps; // null = preset default
  final double? cfg; // null = preset default
  final int seed;
  final int batchSize;

  static final _rng = Random.secure();
  static int randomSeed() => _rng.nextInt(1 << 32) * 1000 + _rng.nextInt(1000);
}

/// Builds the standard ComfyUI text-to-image graph (API format).
///
/// [samplers] / [schedulers] are the names the server supports; when the
/// preset's choice is missing we fall back to something that exists.
Map<String, dynamic> buildTxt2ImgWorkflow(
  GenerationRequest r, {
  List<String> samplers = const [],
  List<String> schedulers = const [],
}) {
  final preset = ModelPreset.forCheckpoint(r.checkpoint);
  final (w, h) = preset.sizeFor(r.aspect);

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
    '6': {
      'class_type': 'CLIPTextEncode',
      'inputs': {'text': r.prompt, 'clip': ['4', 1]},
    },
    '7': {
      'class_type': 'CLIPTextEncode',
      'inputs': {'text': r.negative, 'clip': ['4', 1]},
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
      'inputs': {'samples': ['3', 0], 'vae': ['4', 2]},
    },
    '9': {
      'class_type': 'SaveImage',
      'inputs': {'filename_prefix': 'ComfyGen', 'images': ['8', 0]},
    },
  };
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
        'Workflow → Export (API) and paste that file instead.');
  }
  final nodes = wf.values.whereType<Map>().where((n) => n['class_type'] is String);
  if (nodes.isEmpty) {
    throw WorkflowFormatException('No ComfyUI nodes found in this JSON.');
  }
  if (findPositiveTextNode(wf) == null) {
    throw WorkflowFormatException(
        'Could not find a text prompt node (e.g. CLIPTextEncode) to put your prompt in.');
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
Map<String, dynamic> patchCustomWorkflow(
  Map<String, dynamic> wf, {
  required String prompt,
  int? seed,
}) {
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
    'segment', 'upscale', 'esrgan', 'controlnet', 'clip_vision', 'clipvision', 'ip-adapter',
    'ipadapter', 'inpaint', 'refiner', 'stable_audio', 'ace_step', 'gfpgan', 'codeformer', 'yolov',
  ];
  if (parts.any(n.contains)) return false;
  return !words.any((w) => RegExp('(^|[^a-z])$w(\\d|[^a-z0-9]|\$)').hasMatch(n));
}
