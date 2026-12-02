import 'dart:convert';
import 'dart:typed_data';

import 'package:comfygen/comfy/gen_info.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _png(String prompt) {
  final out = BytesBuilder()..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final len = ByteData(4)..setUint32(0, data.length);
    out
      ..add(len.buffer.asUint8List())
      ..add(latin1.encode(type))
      ..add(data)
      ..add([0, 0, 0, 0]);
  }

  chunk('IHDR', List.filled(13, 0));
  chunk('tEXt', [...latin1.encode('prompt'), 0, ...utf8.encode(prompt)]);
  chunk('IEND', []);
  return out.toBytes();
}

void main() {
  const wf =
      '{"1":{"class_type":"UNETLoader","inputs":{"unet_name":"Sub\\\\flux.safetensors"}},'
      '"8":{"class_type":"KSampler","inputs":{"seed":5,"steps":20,"cfg":4.5,"sampler_name":"euler","scheduler":"simple","denoise":1.0}}}';
  test('reads workflow from PNG and describes it', () {
    final w = embeddedWorkflow(_png(wf))!;
    final lines = describeGeneration(
      asset: {
        'metadata': {'width': 1024, 'height': 768},
        'user_metadata': {
          'comfygen': {'took_seconds': 90, 'model': 'Flux', 'prompt': 'cat'},
        },
      },
      workflow: w,
    );
    final m = Map.fromEntries(lines.map((e) => MapEntry(e.$1, e.$2)));
    expect(m['Resolution'], '1024 × 768');
    expect(m['Generation time'], '1.5 min');
    expect(m['Model files'], 'flux.safetensors');
    expect(m['Sampler'], 'euler');
    expect(m['Seed'], '5');
  });
  test('finds workflow JSON inside other bytes (video)', () {
    final bytes = Uint8List.fromList([1, 2, 3, ...utf8.encode('data$wf'), 9, 9]);
    expect(embeddedWorkflow(bytes)?['8']['inputs']['steps'], 20);
  });
}
