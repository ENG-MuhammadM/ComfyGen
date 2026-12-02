import 'package:comfygen/comfy/recipes.dart';
import 'package:comfygen/comfy/workflow.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pixart', () {
    final r = recipes.firstWhere((r) => r.id == 'pixart_sigma');
    final wf = r.build(prompt: 'cat', negative: 'blurry', aspect: AspectChoice.values.first, seed: 7);
    ServerFiles(
      unet: ['PixArt-Sigma\\PixArt-Sigma-XL-2-1024-MS.safetensors'],
      vae: ['SDXL\\sdxl_vae.safetensors'],
      clip: ['t5xxl_fp16.safetensors'],
    ).resolveNames(wf);
    expect(wf['5']['inputs']['text'], 'cat');
    expect(wf['6']['inputs']['text'], 'blurry');
    expect(wf['8']['inputs']['seed'], 7);
    expect(wf['1']['inputs']['unet_name'], 'PixArt-Sigma\\PixArt-Sigma-XL-2-1024-MS.safetensors');
    expect(wf['3']['inputs']['vae_name'], 'SDXL\\sdxl_vae.safetensors');
  });
}
