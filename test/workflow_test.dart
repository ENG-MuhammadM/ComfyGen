import 'package:comfygen/comfy/comfy_client.dart';

import 'dart:convert';

import 'package:comfygen/comfy/recipes.dart';
import 'package:comfygen/comfy/workflow.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseAddress', () {
    test('adds http and port 8188', () {
      expect(ComfyClient.parseAddress('100.64.1.2').toString(), 'http://100.64.1.2:8188');
      expect(ComfyClient.parseAddress(' my-pc.tail12.ts.net ').toString(), 'http://my-pc.tail12.ts.net:8188');
    });
    test('keeps an explicit port, scheme and path', () {
      expect(ComfyClient.parseAddress('100.64.1.2:9000').toString(), 'http://100.64.1.2:9000');
      expect(ComfyClient.parseAddress('http://pc:80/').port, 80);
      expect(ComfyClient.parseAddress('https://pc.ts.net/comfy/').toString(), 'https://pc.ts.net/comfy');
    });
    test('rejects empty', () {
      expect(() => ComfyClient.parseAddress('  '), throwsA(isA<ComfyException>()));
    });
  });

  test('combo spec parsing handles both formats', () {
    expect(
      ComfyClient.parseComboSpec([
        ['a', 'b'],
        {'tooltip': 'x'},
      ]),
      ['a', 'b'],
    );
    expect(
      ComfyClient.parseComboSpec([
        'COMBO',
        {
          'options': ['x', 'y'],
        },
      ]),
      ['x', 'y'],
    );
    expect(ComfyClient.parseComboSpec(null), isEmpty);
  });

  test('presets by model name', () {
    expect(ModelPreset.forCheckpoint('v1-5-pruned.safetensors').baseSize, 512);
    expect(ModelPreset.forCheckpoint('sd_xl_base_1.0.safetensors').family, 'SDXL');
    expect(ModelPreset.forCheckpoint('flux1-dev-fp8.safetensors').cfg, 1.0);
    expect(ModelPreset.forCheckpoint('dreamshaperXL_lightning.safetensors').steps, 6);
  });

  test('txt2img workflow uses preset and falls back to available sampler', () {
    final wf = buildTxt2ImgWorkflow(
      GenerationRequest(
        checkpoint: 'sd_xl_base_1.0.safetensors',
        prompt: 'a cat',
        aspect: AspectChoice.portraitStandard,
        seed: 42,
      ),
      samplers: ['euler'],
      schedulers: ['normal', 'karras'],
    );
    expect(wf['6']['inputs']['text'], 'a cat');
    expect(wf['5']['inputs']['width'], 896);
    expect(wf['5']['inputs']['height'], 1152);
    expect(wf['3']['inputs']['sampler_name'], 'euler');
    expect(wf['3']['inputs']['scheduler'], 'karras');
    expect(wf['3']['inputs']['seed'], 42);
  });

  group('custom workflow', () {
    // Flux-style graph: SamplerCustomAdvanced -> BasicGuider -> FluxGuidance -> CLIPTextEncode
    final flux = <String, dynamic>{
      '6': {
        'class_type': 'CLIPTextEncode',
        'inputs': {
          'text': 'old',
          'clip': ['11', 0],
        },
      },
      '26': {
        'class_type': 'FluxGuidance',
        'inputs': {
          'guidance': 3.5,
          'conditioning': ['6', 0],
        },
      },
      '22': {
        'class_type': 'BasicGuider',
        'inputs': {
          'model': ['12', 0],
          'conditioning': ['26', 0],
        },
      },
      '25': {
        'class_type': 'RandomNoise',
        'inputs': {'noise_seed': 1},
      },
      '13': {
        'class_type': 'SamplerCustomAdvanced',
        'inputs': {
          'noise': ['25', 0],
          'guider': ['22', 0],
        },
      },
      '9': {
        'class_type': 'SaveImage',
        'inputs': {
          'images': ['8', 0],
        },
      },
    };
    // SD graph where the negative node comes first in the file.
    final sd = <String, dynamic>{
      '7': {
        'class_type': 'CLIPTextEncode',
        'inputs': {'text': 'bad'},
      },
      '6': {
        'class_type': 'CLIPTextEncode',
        'inputs': {'text': 'good'},
      },
      '3': {
        'class_type': 'KSampler',
        'inputs': {
          'seed': 5,
          'positive': ['6', 0],
          'negative': ['7', 0],
        },
      },
    };

    test('finds the positive prompt through guiders', () {
      expect(findPositiveTextNode(flux), '6');
      expect(findPositiveTextNode(sd), '6');
    });

    test('patch sets prompt and seed without touching the original', () {
      final out = patchCustomWorkflow(sd, prompt: 'new', seed: 99);
      expect(out['6']['inputs']['text'], 'new');
      expect(out['7']['inputs']['text'], 'bad');
      expect(out['3']['inputs']['seed'], 99);
      expect(sd['6']['inputs']['text'], 'good');
      final f = patchCustomWorkflow(flux, prompt: 'x', seed: 7);
      expect(f['25']['inputs']['noise_seed'], 7);
    });

    test('UI-format workflow is rejected with a hint', () {
      expect(
        () => validateApiWorkflow({'nodes': [], 'links': []}),
        throwsA(isA<WorkflowFormatException>().having((e) => e.message, 'msg', contains('Export (API)'))),
      );
      validateApiWorkflow(flux);
    });
  });

  test('filters non-image models', () {
    for (final bad in [
      'sam3.pt',
      'SAM3/sam3_hiera.safetensors',
      'RealESRGAN_x4.pth',
      'svd_xt.safetensors',
      'wan2.1_t2v.safetensors',
    ]) {
      expect(isImageGenerationModel(bad), isFalse, reason: bad);
    }
    for (final ok in [
      'sd_xl_base_1.0.safetensors',
      'flux1-dev-fp8.safetensors',
      'juggernautXL_v9.safetensors',
      'samaritan3d.safetensors',
    ]) {
      expect(isImageGenerationModel(ok), isTrue, reason: ok);
    }
  });

  test('auto VAE picks fp16-fix for SDXL and builds Flux from separate files', () {
    const assets = ServerAssets(
      vaes: ['ae.safetensors', 'sdxl-vae-fp16-fix.safetensors', 'vae-ft-mse-840000.safetensors'],
      textEncoders: ['clip_l.safetensors', 't5xxl_fp8_e4m3fn.safetensors'],
    );
    final xl = buildTxt2ImgWorkflow(
      GenerationRequest(checkpoint: 'juggernautXL.safetensors', prompt: 'p'),
      assets: assets,
    );
    expect(xl['10']['inputs']['vae_name'], 'sdxl-vae-fp16-fix.safetensors');
    expect(xl['8']['inputs']['vae'], ['10', 0]);
    final builtin = buildTxt2ImgWorkflow(
      GenerationRequest(checkpoint: 'juggernautXL.safetensors', prompt: 'p', vae: 'builtin'),
      assets: assets,
    );
    expect(builtin.containsKey('10'), isFalse);
    final flux = buildTxt2ImgWorkflow(
      GenerationRequest(checkpoint: 'unet:flux1-dev.safetensors', prompt: 'p'),
      assets: assets,
    );
    expect(flux['12']['inputs']['unet_name'], 'flux1-dev.safetensors');
    expect(flux['11']['inputs']['clip_name2'], 't5xxl_fp8_e4m3fn.safetensors');
    expect(flux['10']['inputs']['vae_name'], 'ae.safetensors');
    expect(
      () => buildTxt2ImgWorkflow(GenerationRequest(checkpoint: 'unet:flux1-dev.safetensors', prompt: 'p')),
      throwsA(isA<WorkflowFormatException>()),
    );
  });

  test('recipes fill prompt, size, seed, steps and negative', () {
    for (final r in recipes) {
      final wf = r.build(
        prompt: 'a fox',
        negative: 'blurry',
        aspect: AspectChoice.portraitStandard,
        steps: 9,
        cfg: 2.0,
        seed: 7,
      );
      final text = findPositiveTextNode(wf)!;
      final ins = wf[text]['inputs'] as Map;
      expect(ins['text'] ?? ins['prompt'], 'a fox', reason: r.id);
      final (w, _) = AspectChoice.portraitStandard.size(r.megapixels);
      expect(jsonEncode(wf).contains('"width":$w'), isTrue, reason: r.id);
      expect(jsonEncode(wf).contains('"seed":7') || jsonEncode(wf).contains('"noise_seed":7'), isTrue, reason: r.id);
      for (final at in r.stepsAt) {
        final [n, k] = at.split('.');
        expect(wf[n]['inputs'][k], 9, reason: r.id);
      }
      if (r.negativeAt != null) {
        final [n, k] = r.negativeAt!.split('.');
        expect(wf[n]['inputs'][k], 'blurry', reason: r.id);
      }
    }
  });

  test('aspect sizes and video frame rules', () {
    expect(AspectChoice.square.size(1), (1024, 1024));
    expect(AspectChoice.widescreen.size(1), (1376, 768));
    expect(minimaxFrames(2.33), 56);
    expect(ltxvFrames(2.7), 65);
  });

  test('recipe availability checks server files', () {
    final files = ServerFiles(
      unet: ['z_image_turbo_bf16.safetensors'],
      clip: ['qwen_3_4b.safetensors'],
      vae: ['ae.safetensors'],
    );
    expect(recipes.where((r) => r.availableOn(files)).map((r) => r.id), ['zimage_turbo']);
  });
}
