import 'dart:convert';
import 'dart:math';

import 'workflow.dart';

/// A ready-made, tested workflow for one model family (taken from ComfyUI's
/// own templates). The app fills in prompt, size, seed, steps and guidance.
class Recipe {
  const Recipe({
    required this.id,
    required this.label,
    required this.requires,
    required this.json,
    required this.steps,
    required this.cfg,
    this.stepsAt = const [],
    this.cfgAt = const [],
    this.negativeAt,
    this.video = false,
    this.imageAt,
    this.megapixels = 1.0,
    this.lengthAt,
    this.lengthFor,
  });

  /// True for text-to-video recipes.
  final bool video;

  /// "node.input" that takes an uploaded start image (image-to-video recipes).
  final String? imageAt;
  bool get needsImage => imageAt != null;

  /// Default picture size in megapixels.
  final double megapixels;

  /// "node.input" holding the frame count, and how to turn seconds into frames.
  final String? lengthAt;
  final int Function(double seconds)? lengthFor;

  final String id;
  final String label;

  /// Files that must exist on the server, as "kind:file" (kind: ckpt, unet, clip, vae, lora).
  final List<String> requires;
  final String json;
  final int steps;
  final double cfg;
  final List<String> stepsAt; // "node.input"
  final List<String> cfgAt;
  final String? negativeAt;

  String get modelId => 'recipe:$id';

  bool availableOn(ServerFiles files) => requires.every(files.has);

  Map<String, dynamic> build({
    required String prompt,
    String negative = '',
    required AspectChoice aspect,
    int? steps,
    double? cfg,
    int? seed,
    double seconds = 3,
    double? megapixels,
    String? imageName,
  }) {
    final wf = patchCustomWorkflow(jsonDecode(json) as Map<String, dynamic>, prompt: prompt, seed: seed);
    final (w, h) = aspect.size(megapixels ?? this.megapixels);
    for (final node in wf.values) {
      final inputs = (node as Map)['inputs'] as Map;
      if (inputs['width'] is num) inputs['width'] = w;
      if (inputs['height'] is num) inputs['height'] = h;
      if (inputs['resolution'] is num) inputs['resolution'] = w > h ? w : h;
      if (node['class_type'] == 'SaveImage') inputs['filename_prefix'] = 'ComfyGen';
      if (node['class_type'] == 'SaveVideo') inputs['filename_prefix'] = 'video/ComfyGen';
    }
    void set(List<String> at, Object value) {
      for (final p in at) {
        final [node, key] = p.split('.');
        ((wf[node] as Map)['inputs'] as Map)[key] = value;
      }
    }

    set(stepsAt, steps ?? this.steps);
    set(cfgAt, cfg ?? this.cfg);
    if (imageAt != null && imageName != null) set([imageAt!], imageName);
    if (lengthAt != null && lengthFor != null) set([lengthAt!], lengthFor!(seconds));
    if (negativeAt != null && negative.trim().isNotEmpty) set([negativeAt!], negative);
    return wf;
  }
}

/// Model files present on the server.
class ServerFiles {
  ServerFiles({
    this.ckpt = const [],
    this.unet = const [],
    this.clip = const [],
    this.vae = const [],
    this.lora = const [],
  });
  final List<String> ckpt, unet, clip, vae, lora;

  bool has(String spec) {
    final i = spec.indexOf(':');
    final kind = spec.substring(0, i);
    final file = spec.substring(i + 1);
    final list = switch (kind) {
      'ckpt' => ckpt,
      'unet' => unet,
      'clip' => clip,
      'vae' => vae,
      'lora' => lora,
      _ => const <String>[],
    };
    return list.any((f) => f == file || f.endsWith('/$file') || f.endsWith('\\$file'));
  }

  /// Replaces loader file names with the server's own entry (which may sit in a subfolder).
  void resolveNames(Map<String, dynamic> wf) {
    const keys = {
      'unet_name': 'unet',
      'ckpt_name': 'ckpt',
      'clip_name': 'clip',
      'clip_name1': 'clip',
      'clip_name2': 'clip',
      'vae_name': 'vae',
      'lora_name': 'lora',
    };
    for (final node in wf.values) {
      final inputs = (node as Map)['inputs'];
      if (inputs is! Map) continue;
      keys.forEach((k, kind) {
        final v = inputs[k];
        if (v is! String) return;
        final list = switch (kind) {
          'ckpt' => ckpt,
          'unet' => unet,
          'clip' => clip,
          'vae' => vae,
          _ => lora,
        };
        if (list.contains(v)) return;
        final hit = list.where((f) => f.endsWith('/$v') || f.endsWith('\\$v')).firstOrNull;
        if (hit != null) inputs[k] = hit;
      });
    }
  }

  /// Files used by any recipe (so they aren't listed again as plain checkpoints).
  static Set<String> usedBy(Iterable<Recipe> recipes) => {
    for (final r in recipes)
      for (final s in r.requires) s.substring(s.indexOf(':') + 1),
  };
}

/// Tested on the user's server (ComfyUI 0.47, RTX 5090) on 2026-12-02.
const recipes = <Recipe>[
  Recipe(
    id: 'pixart_sigma',
    label: 'PixArt Sigma 1024  ·  fast',
    requires: ['unet:PixArt-Sigma-XL-2-1024-MS.safetensors', 'clip:t5xxl_fp16.safetensors', 'vae:sdxl_vae.safetensors'],
    steps: 20,
    cfg: 4.5,
    stepsAt: ['8.steps'],
    cfgAt: ['8.cfg'],
    negativeAt: '6.text',
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"PixArt-Sigma-XL-2-1024-MS.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"t5xxl_fp16.safetensors","type":"pixart","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"sdxl_vae.safetensors"}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"6":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"7":{"class_type":"EmptyLatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"8":{"class_type":"KSampler","inputs":{"model":["1",0],"seed":42,"steps":20,"cfg":4.5,"sampler_name":"euler","scheduler":"normal","positive":["5",0],"negative":["6",0],"latent_image":["7",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["8",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'krea2_raw',
    label: 'Krea 2 Raw  ·  detailed',
    requires: [
      'unet:krea2_raw_fp8_scaled.safetensors',
      'clip:qwen3vl_4b_bf16.safetensors',
      'vae:qwen_image_vae.safetensors',
    ],
    steps: 28,
    cfg: 4.5,
    stepsAt: ['8.steps'],
    cfgAt: ['8.cfg'],
    negativeAt: '6.text',
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"krea2_raw_fp8_scaled.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_4b_bf16.safetensors","type":"krea2","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"qwen_image_vae.safetensors"}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"6":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"7":{"class_type":"EmptyLatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"8":{"class_type":"KSampler","inputs":{"model":["1",0],"seed":42,"steps":28,"cfg":4.5,"sampler_name":"euler","scheduler":"simple","positive":["5",0],"negative":["6",0],"latent_image":["7",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["8",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'zimage_turbo',
    label: 'Z-Image Turbo  ·  fast, photoreal',
    requires: ['unet:z_image_turbo_bf16.safetensors', 'clip:qwen_3_4b.safetensors', 'vae:ae.safetensors'],
    steps: 8,
    cfg: 1.0,
    stepsAt: ['8.steps'],
    cfgAt: ['8.cfg'],
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"z_image_turbo_bf16.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen_3_4b.safetensors","type":"lumina2","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"ae.safetensors"}},"4":{"class_type":"ModelSamplingAuraFlow","inputs":{"model":["1",0],"shift":3.0}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"6":{"class_type":"ConditioningZeroOut","inputs":{"conditioning":["5",0]}},"7":{"class_type":"EmptySD3LatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"8":{"class_type":"KSampler","inputs":{"model":["4",0],"seed":42,"steps":8,"cfg":1.0,"sampler_name":"res_multistep","scheduler":"simple","positive":["5",0],"negative":["6",0],"latent_image":["7",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["8",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'sensenova',
    label: 'SenseNova U1.6  ·  fastest',
    requires: [
      'ckpt:sensenova_u1.6_8b_mot_int8_convrot.safetensors',
      'lora:sensenova_u1.6_8b_mot_8step_lora_bf16.safetensors',
    ],
    steps: 8,
    cfg: 1.0,
    stepsAt: ['6.steps'],
    cfgAt: ['6.cfg'],
    negativeAt: '4.text',
    json: '{"1":{"class_type":"CheckpointLoaderSimple","inputs":{"ckpt_name":"sensenova_u1.6_8b_mot_int8_convrot.safetensors"}},"2":{"class_type":"LoraLoaderModelOnly","inputs":{"model":["1",0],"lora_name":"sensenova_u1.6_8b_mot_8step_lora_bf16.safetensors","strength_model":1.0}},"3":{"class_type":"CLIPTextEncode","inputs":{"clip":["1",1],"text":""}},"4":{"class_type":"CLIPTextEncode","inputs":{"clip":["1",1],"text":""}},"5":{"class_type":"EmptyHiDreamO1LatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"6":{"class_type":"KSampler","inputs":{"model":["2",0],"seed":42,"steps":8,"cfg":1.0,"sampler_name":"euler","scheduler":"simple","positive":["3",0],"negative":["4",0],"latent_image":["5",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["6",0],"vae":["1",2]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'qwen_image_21',
    label: 'Qwen-Image 2.1  ·  great with text in images',
    requires: [
      'unet:qwen_image_2.1_int8_convrot.safetensors',
      'clip:qwen3vl_8b_int8_convrot.safetensors',
      'vae:qwen_image_2.1_vae_bf16.safetensors',
    ],
    steps: 25,
    cfg: 1.0,
    stepsAt: ['7.steps'],
    cfgAt: ['7.cfg'],
    negativeAt: '5.negative_prompt',
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"qwen_image_2.1_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_8b_int8_convrot.safetensors","type":"qwen_image","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"qwen_image_2.1_vae_bf16.safetensors"}},"4":{"class_type":"QwenImage21Cache","inputs":{"model":["1",0],"device":"auto","dtype":"default"}},"5":{"class_type":"TextEncodeQwenImage21","inputs":{"clip":["2",0],"prompt":"","negative_prompt":"","resolution":1024}},"6":{"class_type":"EmptyLatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"7":{"class_type":"KSampler","inputs":{"model":["4",0],"seed":42,"steps":25,"cfg":1.0,"sampler_name":"euler","scheduler":"simple","positive":["5",0],"negative":["5",1],"latent_image":["6",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["7",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'flux2_klein_9b',
    label: 'FLUX.2 Klein 9B  ·  high quality',
    requires: [
      'unet:flux-2-klein-base-9b.safetensors',
      'clip:qwen_3_8b_fp8mixed.safetensors',
      'vae:full_encoder_small_decoder.safetensors',
    ],
    steps: 20,
    cfg: 5.0,
    stepsAt: ['8.steps'],
    cfgAt: ['6.cfg'],
    negativeAt: '5.text',
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"flux-2-klein-base-9b.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen_3_8b_fp8mixed.safetensors","type":"flux2","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"full_encoder_small_decoder.safetensors"}},"4":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"6":{"class_type":"CFGGuider","inputs":{"model":["1",0],"positive":["4",0],"negative":["5",0],"cfg":5.0}},"7":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"euler"}},"8":{"class_type":"Flux2Scheduler","inputs":{"steps":20,"width":1024,"height":1024}},"9":{"class_type":"RandomNoise","inputs":{"noise_seed":42}},"10":{"class_type":"EmptyFlux2LatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"11":{"class_type":"SamplerCustomAdvanced","inputs":{"noise":["9",0],"guider":["6",0],"sampler":["7",0],"sigmas":["8",0],"latent_image":["10",0]}},"90":{"class_type":"VAEDecode","inputs":{"samples":["11",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'minimax_h3',
    label: 'MiniMax H3 Image',
    requires: [
      'unet:minimax_h3_image_pruned_int8_convrot.safetensors',
      'clip:qwen3vl_32b_minimax_h3_int8_convrot.safetensors',
      'vae:minimax_h3_image_vae_fp16.safetensors',
    ],
    steps: 6,
    cfg: 1.0,
    stepsAt: ['6.steps'],
    cfgAt: ['6.cfg'],
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"minimax_h3_image_pruned_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_32b_minimax_h3_int8_convrot.safetensors","type":"minimax","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_image_vae_fp16.safetensors"}},"4":{"class_type":"MiniMaxH3ImageConditioning","inputs":{"clip":["2",0],"vae":["3",0],"prompt":"","width":1024,"height":1024}},"5":{"class_type":"ConditioningZeroOut","inputs":{"conditioning":["4",0]}},"6":{"class_type":"KSampler","inputs":{"model":["1",0],"seed":42,"steps":6,"cfg":1.0,"sampler_name":"euler","scheduler":"simple","positive":["4",0],"negative":["5",0],"latent_image":["4",1],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["6",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'moss_image',
    label: 'MOSS Image',
    requires: [
      'unet:moss_image_sft_int8_convrot.safetensors',
      'clip:qwen3.5_9b_w4a8_gptq.safetensors',
      'vae:flux2-vae_small.safetensors',
    ],
    steps: 25,
    cfg: 2.5,
    stepsAt: ['8.steps'],
    cfgAt: ['8.cfg'],
    negativeAt: '6.text',
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"moss_image_sft_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3.5_9b_w4a8_gptq.safetensors","type":"moss_image","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"flux2-vae_small.safetensors"}},"4":{"class_type":"SkipLayerGuidanceDiTSimple","inputs":{"model":["1",0],"double_layers":"","single_layers":"22","start_percent":0.0,"end_percent":0.5}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"6":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":"nsfw, worst quality, bad anatomy, watermark, jpeg artifact"}},"7":{"class_type":"EmptyFlux2LatentImage","inputs":{"width":1024,"height":1024,"batch_size":1}},"8":{"class_type":"KSampler","inputs":{"model":["4",0],"seed":42,"steps":25,"cfg":2.5,"sampler_name":"er_sde","scheduler":"simple","positive":["5",0],"negative":["6",0],"latent_image":["7",0],"denoise":1.0}},"90":{"class_type":"VAEDecode","inputs":{"samples":["8",0],"vae":["3",0]}},"91":{"class_type":"SaveImage","inputs":{"images":["90",0],"filename_prefix":"ComfyGen"}}}',
  ),
  Recipe(
    id: 'minimax_h3_video_turbo',
    label: 'MiniMax H3 Video Turbo  ·  fast, with sound',
    video: true,
    requires: [
      'unet:minimax_h3_fl2va_pruned_int8_convrot.safetensors',
      'clip:qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors',
      'vae:minimax_h3_video_vae_int8_convrot.safetensors',
      'vae:minimax_h3_audio_vae_fp32.safetensors',
      'lora:minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors',
    ],
    steps: 8,
    cfg: 1.0,
    stepsAt: ['9.steps'],
    megapixels: 0.4,
    lengthAt: '5.length',
    lengthFor: minimaxFrames,
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"minimax_h3_fl2va_pruned_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors","type":"minimax","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_video_vae_int8_convrot.safetensors"}},"4":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_audio_vae_fp32.safetensors"}},"5":{"class_type":"MiniMaxH3ImageToVideo","inputs":{"clip":["2",0],"vae":["3",0],"prompt":"","width":832,"height":480,"length":56}},"6":{"class_type":"LoraLoaderModelOnly","inputs":{"model":["1",0],"lora_name":"minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors","strength_model":1.0}},"7":{"class_type":"BasicGuider","inputs":{"model":["6",0],"conditioning":["5",0]}},"8":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"res_multistep"}},"9":{"class_type":"BasicScheduler","inputs":{"model":["6",0],"scheduler":"simple","steps":8,"denoise":1.0}},"10":{"class_type":"RandomNoise","inputs":{"noise_seed":42}},"11":{"class_type":"SamplerCustomAdvanced","inputs":{"noise":["10",0],"guider":["7",0],"sampler":["8",0],"sigmas":["9",0],"latent_image":["5",1]}},"12":{"class_type":"VAEDecode","inputs":{"samples":["11",0],"vae":["3",0]}},"13":{"class_type":"VAEDecodeAudio","inputs":{"samples":["11",0],"vae":["4",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["12",0],"fps":24.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto","audio":["13",0]}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
  Recipe(
    id: 'minimax_h3_video',
    label: 'MiniMax H3 Video  ·  best quality, with sound',
    video: true,
    requires: [
      'unet:minimax_h3_fl2va_pruned_int8_convrot.safetensors',
      'clip:qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors',
      'vae:minimax_h3_video_vae_int8_convrot.safetensors',
      'vae:minimax_h3_audio_vae_fp32.safetensors',
    ],
    steps: 20,
    cfg: 1.0,
    stepsAt: ['9.steps'],
    megapixels: 0.4,
    lengthAt: '5.length',
    lengthFor: minimaxFrames,
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"minimax_h3_fl2va_pruned_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors","type":"minimax","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_video_vae_int8_convrot.safetensors"}},"4":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_audio_vae_fp32.safetensors"}},"5":{"class_type":"MiniMaxH3ImageToVideo","inputs":{"clip":["2",0],"vae":["3",0],"prompt":"","width":832,"height":480,"length":56}},"7":{"class_type":"BasicGuider","inputs":{"model":["1",0],"conditioning":["5",0]}},"8":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"res_multistep"}},"9":{"class_type":"BasicScheduler","inputs":{"model":["1",0],"scheduler":"simple","steps":20,"denoise":1.0}},"10":{"class_type":"RandomNoise","inputs":{"noise_seed":42}},"11":{"class_type":"SamplerCustomAdvanced","inputs":{"noise":["10",0],"guider":["7",0],"sampler":["8",0],"sigmas":["9",0],"latent_image":["5",1]}},"12":{"class_type":"VAEDecode","inputs":{"samples":["11",0],"vae":["3",0]}},"13":{"class_type":"VAEDecodeAudio","inputs":{"samples":["11",0],"vae":["4",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["12",0],"fps":24.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto","audio":["13",0]}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
  Recipe(
    id: 'ltxv_2b',
    label: 'LTX Video 2B  ·  fastest, no sound',
    video: true,
    requires: [
      'unet:ltxv-2b-0.9.8-distilled-fp8.safetensors',
      'clip:t5xxl_fp8_e4m3fn_scaled.safetensors',
      'vae:LTXV-13B-0.9.8-distilled-VAE.safetensors',
    ],
    steps: 8,
    cfg: 1.0,
    negativeAt: '5.text',
    megapixels: 0.4,
    lengthAt: '7.length',
    lengthFor: ltxvFrames,
    json: '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"ltxv-2b-0.9.8-distilled-fp8.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"t5xxl_fp8_e4m3fn_scaled.safetensors","type":"ltxv","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"LTXV-13B-0.9.8-distilled-VAE.safetensors"}},"4":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":"low quality, worst quality, deformed, distorted, disfigured, motion smear, motion artifacts, fused fingers, bad anatomy, weird hand, ugly"}},"6":{"class_type":"LTXVConditioning","inputs":{"positive":["4",0],"negative":["5",0],"frame_rate":24.0}},"7":{"class_type":"EmptyLTXVLatentVideo","inputs":{"width":768,"height":512,"length":65,"batch_size":1}},"8":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"euler"}},"9":{"class_type":"ManualSigmas","inputs":{"sigmas":"1.0, 0.9937, 0.9875, 0.9812, 0.975, 0.9094, 0.725, 0.4219, 0.0"}},"10":{"class_type":"SamplerCustom","inputs":{"model":["1",0],"add_noise":true,"noise_seed":42,"cfg":1.0,"positive":["6",0],"negative":["6",1],"sampler":["8",0],"sigmas":["9",0],"latent_image":["7",0]}},"11":{"class_type":"VAEDecode","inputs":{"samples":["10",0],"vae":["3",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["11",0],"fps":24.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto"}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
  Recipe(
    id: 'minimax_h3_i2v_turbo',
    label: 'MiniMax H3 Image→Video Turbo  ·  fast, with sound',
    video: true,
    imageAt: '20.image',
    requires: [
      'unet:minimax_h3_fl2va_pruned_int8_convrot.safetensors',
      'clip:qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors',
      'vae:minimax_h3_video_vae_int8_convrot.safetensors',
      'vae:minimax_h3_audio_vae_fp32.safetensors',
      'lora:minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors',
    ],
    steps: 8,
    cfg: 1.0,
    stepsAt: ['9.steps'],
    megapixels: 0.4,
    lengthAt: '5.length',
    lengthFor: minimaxFrames,
    json: '{"20":{"class_type":"LoadImage","inputs":{"image":"input.png"}},"1":{"class_type":"UNETLoader","inputs":{"unet_name":"minimax_h3_fl2va_pruned_int8_convrot.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors","type":"minimax","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_video_vae_int8_convrot.safetensors"}},"4":{"class_type":"VAELoader","inputs":{"vae_name":"minimax_h3_audio_vae_fp32.safetensors"}},"5":{"class_type":"MiniMaxH3ImageToVideo","inputs":{"clip":["2",0],"vae":["3",0],"prompt":"","width":832,"height":480,"length":56,"first_frame":["20",0]}},"6":{"class_type":"LoraLoaderModelOnly","inputs":{"model":["1",0],"lora_name":"minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors","strength_model":1.0}},"7":{"class_type":"BasicGuider","inputs":{"model":["6",0],"conditioning":["5",0]}},"8":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"res_multistep"}},"9":{"class_type":"BasicScheduler","inputs":{"model":["6",0],"scheduler":"simple","steps":8,"denoise":1.0}},"10":{"class_type":"RandomNoise","inputs":{"noise_seed":42}},"11":{"class_type":"SamplerCustomAdvanced","inputs":{"noise":["10",0],"guider":["7",0],"sampler":["8",0],"sigmas":["9",0],"latent_image":["5",1]}},"12":{"class_type":"VAEDecode","inputs":{"samples":["11",0],"vae":["3",0]}},"13":{"class_type":"VAEDecodeAudio","inputs":{"samples":["11",0],"vae":["4",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["12",0],"fps":24.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto","audio":["13",0]}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
  Recipe(
    id: 'ltxv_2b_i2v',
    label: 'LTX Video 2B Image→Video  ·  fastest, no sound',
    video: true,
    imageAt: '20.image',
    requires: [
      'unet:ltxv-2b-0.9.8-distilled-fp8.safetensors',
      'clip:t5xxl_fp8_e4m3fn_scaled.safetensors',
      'vae:LTXV-13B-0.9.8-distilled-VAE.safetensors',
    ],
    steps: 8,
    cfg: 1.0,
    negativeAt: '5.text',
    megapixels: 0.4,
    lengthAt: '21.length',
    lengthFor: ltxvFrames,
    json: '{"20":{"class_type":"LoadImage","inputs":{"image":"input.png"}},"1":{"class_type":"UNETLoader","inputs":{"unet_name":"ltxv-2b-0.9.8-distilled-fp8.safetensors","weight_dtype":"default"}},"2":{"class_type":"CLIPLoader","inputs":{"clip_name":"t5xxl_fp8_e4m3fn_scaled.safetensors","type":"ltxv","device":"default"}},"3":{"class_type":"VAELoader","inputs":{"vae_name":"LTXV-13B-0.9.8-distilled-VAE.safetensors"}},"4":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":""}},"5":{"class_type":"CLIPTextEncode","inputs":{"clip":["2",0],"text":"low quality, worst quality, deformed, distorted, disfigured, motion smear, motion artifacts, fused fingers, bad anatomy, weird hand, ugly"}},"21":{"class_type":"LTXVImgToVideo","inputs":{"positive":["4",0],"negative":["5",0],"vae":["3",0],"image":["20",0],"width":768,"height":512,"length":65,"batch_size":1,"strength":1.0}},"6":{"class_type":"LTXVConditioning","inputs":{"positive":["21",0],"negative":["21",1],"frame_rate":24.0}},"8":{"class_type":"KSamplerSelect","inputs":{"sampler_name":"euler"}},"9":{"class_type":"ManualSigmas","inputs":{"sigmas":"1.0, 0.9937, 0.9875, 0.9812, 0.975, 0.9094, 0.725, 0.4219, 0.0"}},"10":{"class_type":"SamplerCustom","inputs":{"model":["1",0],"add_noise":true,"noise_seed":42,"cfg":1.0,"positive":["6",0],"negative":["6",1],"sampler":["8",0],"sigmas":["9",0],"latent_image":["21",2]}},"11":{"class_type":"VAEDecode","inputs":{"samples":["10",0],"vae":["3",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["11",0],"fps":24.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto"}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
  Recipe(
    id: 'wan22_i2v',
    label: 'Wan 2.2 14B Image→Video  ·  high quality, no sound',
    video: true,
    imageAt: '200.image',
    requires: [
      'unet:wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors',
      'unet:wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors',
      'lora:wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors',
      'lora:wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors',
      'clip:umt5_xxl_fp8_e4m3fn_scaled.safetensors',
      'vae:wan_2.1_vae.safetensors',
    ],
    steps: 4,
    cfg: 1.0,
    megapixels: 0.4,
    lengthAt: '11.length',
    lengthFor: wanFrames,
    json: '{"200":{"class_type":"LoadImage","inputs":{"image":"input.png"}},"1":{"class_type":"UNETLoader","inputs":{"unet_name":"wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors","weight_dtype":"default"}},"2":{"class_type":"UNETLoader","inputs":{"unet_name":"wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors","weight_dtype":"default"}},"3":{"class_type":"LoraLoaderModelOnly","inputs":{"model":["1",0],"lora_name":"wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors","strength_model":1.0}},"4":{"class_type":"LoraLoaderModelOnly","inputs":{"model":["2",0],"lora_name":"wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors","strength_model":1.0}},"5":{"class_type":"ModelSamplingSD3","inputs":{"model":["3",0],"shift":5.0}},"6":{"class_type":"ModelSamplingSD3","inputs":{"model":["4",0],"shift":5.0}},"7":{"class_type":"CLIPLoader","inputs":{"clip_name":"umt5_xxl_fp8_e4m3fn_scaled.safetensors","type":"wan","device":"default"}},"8":{"class_type":"VAELoader","inputs":{"vae_name":"wan_2.1_vae.safetensors"}},"9":{"class_type":"CLIPTextEncode","inputs":{"clip":["7",0],"text":""}},"10":{"class_type":"CLIPTextEncode","inputs":{"clip":["7",0],"text":""}},"11":{"class_type":"WanImageToVideo","inputs":{"positive":["9",0],"negative":["10",0],"vae":["8",0],"width":832,"height":480,"length":49,"batch_size":1,"start_image":["200",0]}},"12":{"class_type":"KSamplerAdvanced","inputs":{"model":["5",0],"add_noise":"enable","noise_seed":42,"steps":4,"cfg":1.0,"sampler_name":"euler","scheduler":"simple","positive":["11",0],"negative":["11",1],"latent_image":["11",2],"start_at_step":0,"end_at_step":2,"return_with_leftover_noise":"enable"}},"13":{"class_type":"KSamplerAdvanced","inputs":{"model":["6",0],"add_noise":"disable","noise_seed":42,"steps":4,"cfg":1.0,"sampler_name":"euler","scheduler":"simple","positive":["11",0],"negative":["11",1],"latent_image":["12",0],"start_at_step":2,"end_at_step":10000,"return_with_leftover_noise":"disable"}},"14":{"class_type":"VAEDecode","inputs":{"samples":["13",0],"vae":["8",0]}},"90":{"class_type":"CreateVideo","inputs":{"images":["14",0],"fps":16.0,"bit_depth":"auto","color_space":"sRGB","chroma_subsampling":"auto","codec":"auto"}},"91":{"class_type":"SaveVideo","inputs":{"video":["90",0],"filename_prefix":"video/ComfyGen","format":"auto","format.codec":"auto","codec":"auto"}}}',
  ),
];

Recipe? recipeFor(String modelId) {
  for (final r in recipes) {
    if (r.modelId == modelId) return r;
  }
  return null;
}

/// MiniMax H3 frame count rule (from its ComfyUI template), 24 fps.
int minimaxFrames(double seconds) {
  final f = max(5, (seconds * 24).round());
  return f + (5 - f % 17) % 17;
}

/// LTX Video wants 8n+1 frames, 24 fps.
int ltxvFrames(double seconds) => (seconds * 24 / 8).round() * 8 + 1;

/// Wan wants 4n+1 frames at 16 fps.
int wanFrames(double seconds) => (seconds * 16 / 4).round() * 4 + 1;
