import 'package:comfygen/comfy/model_store.dart';
import 'package:flutter_test/flutter_test.dart';

CatalogModel m(Map<String, dynamic> r) => CatalogModel(r);

void main() {
  test('categories', () {
    expect(m({'type': 'lora', 'base': 'FLUX.1', 'filename': 'x.safetensors'}).category, 'LoRAs');
    expect(
      m({'type': 'diffusion_model', 'base': 'Wan2.2', 'filename': 'wan2.2_i2v_high_noise.safetensors'}).category,
      'Image to video',
    );
    expect(
      m({'type': 'diffusion_model', 'base': 'Wan2.1', 'filename': 'wan2.1_t2v_1.3B.safetensors'}).category,
      'Text to video',
    );
    expect(
      m({'type': 'diffusion_model', 'base': 'FLUX.1', 'filename': 'flux1-dev.safetensors'}).category,
      'Image models',
    );
    expect(
      m({'type': 'diffusion_model', 'base': 'Qwen-Image-Edit', 'filename': 'q.safetensors'}).category,
      'Image editing',
    );
  });

  test('on server compares within the folder', () {
    final ck = m({'type': 'checkpoint', 'filename': 'flux1-dev-fp8.safetensors', 'save_path': 'default'});
    expect(
      ck.onServer({
        'diffusion_models': ['flux1-dev-fp8.safetensors'],
      }),
      isFalse,
    );
    expect(
      ck.onServer({
        'checkpoints': ['flux1-dev-fp8.safetensors'],
      }),
      isTrue,
    );
    final sub = m({'type': 'checkpoint', 'filename': 'model.safetensors', 'save_path': 'checkpoints/SUPIR'});
    expect(
      sub.onServer({
        'checkpoints': ['model.safetensors'],
      }),
      isFalse,
    );
    expect(
      sub.onServer({
        'checkpoints': ['SUPIR\\model.safetensors'],
      }),
      isTrue,
    );
  });

  test('requirements resolve against server and catalog', () {
    final wan = m({
      'type': 'diffusion_model',
      'base': 'Wan2.2',
      'filename': 'wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors',
    });
    final catalog = [
      m({'type': 'clip', 'filename': 'umt5_xxl_fp8_e4m3fn_scaled.safetensors'}),
      m({'type': 'vae', 'filename': 'wan_2.1_vae.safetensors'}),
      m({'type': 'diffusion_model', 'base': 'Wan2.2', 'filename': 'wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors'}),
    ];
    final r = resolveNeeds(wan, catalog, {'wan_2.1_vae.safetensors'});
    expect(r.length, 3);
    expect(r[0].onServer, isFalse);
    expect(r[0].offer?.filename, 'umt5_xxl_fp8_e4m3fn_scaled.safetensors');
    expect(r[1].onServer, isTrue);
    expect(r[2].offer?.filename, 'wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors');
    expect(requirementsFor(m({'type': 'lora', 'base': 'SDXL'})).note, contains('SDXL'));
  });
}
