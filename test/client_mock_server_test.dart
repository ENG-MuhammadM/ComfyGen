// Runs the client against tool/mock_comfy_server.py (needs python3 + aiohttp + pillow).
import 'dart:convert';
import 'dart:io';

import 'package:comfygen/comfy/comfy_client.dart';
import 'package:comfygen/comfy/workflow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  late Process server;
  late Uri base;

  setUpAll(() async {
    final port = 18000 + DateTime.now().millisecond;
    server = await Process.start('python3', ['tool/mock_comfy_server.py', '--port', '$port']);
    base = Uri.parse('http://127.0.0.1:$port');
    for (var i = 0; i < 50; i++) {
      try {
        await http.get(base.replace(path: '/system_stats'));
        return;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
    fail('mock server did not start');
  });

  tearDownAll(() => server.kill());

  test('discovers server info, checkpoints and samplers', () async {
    final c = ComfyClient(base);
    final info = await c.ping();
    expect(info.version, '0.3.75');
    expect(info.device, 'NVIDIA GeForce RTX 4090');
    expect(await c.checkpoints(), contains('sd_xl_base_1.0.safetensors'));
    expect(await c.comboOptions('KSampler', 'scheduler'), contains('karras'));
  });

  test('generates an image with progress and previews', () async {
    final c = ComfyClient(base);
    final wf = buildTxt2ImgWorkflow(
      GenerationRequest(checkpoint: 'v1-5-pruned-emaonly.safetensors', prompt: 'a red fox', steps: 12),
    );
    final events = await c.generate(wf).toList();
    final progress = events.whereType<ProgressEvent>().toList();
    expect(progress.last.value, 12);
    expect(events.whereType<PreviewEvent>(), isNotEmpty);
    final done = events.whereType<DoneEvent>().single;
    expect(done.images.single.bytes.sublist(1, 4), utf8.encode('PNG'));
    final sent = jsonDecode((await http.get(base.replace(path: '/_debug/last'))).body);
    expect(sent['client_id'], c.clientId);
  });

  test('reports validation errors from /prompt', () async {
    final c = ComfyClient(base);
    final wf = buildTxt2ImgWorkflow(GenerationRequest(checkpoint: 'missing.safetensors', prompt: 'x'));
    await expectLater(
      c.generate(wf).toList(),
      throwsA(isA<ComfyException>().having((e) => e.message, 'msg', contains('not in list'))),
    );
  });

  test('reports execution errors', () async {
    final c = ComfyClient(base);
    final wf = buildTxt2ImgWorkflow(GenerationRequest(checkpoint: 'v1-5-pruned-emaonly.safetensors', prompt: 'FAIL'));
    await expectLater(
      c.generate(wf).toList(),
      throwsA(isA<ComfyException>().having((e) => e.message, 'msg', contains('out of memory'))),
    );
  });

  test('cancel interrupts the running job', () async {
    final c = ComfyClient(base);
    final wf = buildTxt2ImgWorkflow(
      GenerationRequest(checkpoint: 'v1-5-pruned-emaonly.safetensors', prompt: 'slow', steps: 60),
    );
    final future = c.generate(wf).toList();
    await Future.delayed(const Duration(milliseconds: 800));
    await c.cancel();
    await expectLater(future, throwsA(isA<ComfyException>().having((e) => e.message, 'msg', 'Cancelled.')));
  });

  test('unreachable server gives a friendly error', () async {
    final c = ComfyClient(Uri.parse('http://127.0.0.1:1'));
    await expectLater(c.ping(), throwsA(isA<ComfyException>().having((e) => e.message, 'msg', contains('Tailscale'))));
  });
}
