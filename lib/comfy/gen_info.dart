import 'dart:convert';
import 'dart:typed_data';

/// The ComfyUI API workflow embedded in an output file, or null.
/// PNG: tEXt chunk "prompt". MP4/other: the first JSON object that looks like a workflow.
Map<String, dynamic>? embeddedWorkflow(Uint8List b) {
  if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
    var i = 8;
    while (i + 8 <= b.length) {
      final len = ByteData.sublistView(b, i, i + 4).getUint32(0);
      final type = latin1.decode(b.sublist(i + 4, i + 8));
      final end = i + 8 + len;
      if (end > b.length) break;
      if (type == 'tEXt' || type == 'iTXt') {
        final data = b.sublist(i + 8, end);
        final z = data.indexOf(0);
        if (z > 0 && latin1.decode(data.sublist(0, z)) == 'prompt') {
          var text = data.sublist(z + 1);
          if (type == 'iTXt') {
            // compression flag, method, language\0, translated keyword\0
            var k = 2;
            for (var n = 0; n < 2; n++) {
              k = text.indexOf(0, k) + 1;
            }
            text = text.sublist(k);
          }
          final w = _tryWorkflow(utf8.decode(text, allowMalformed: true));
          if (w != null) return w;
        }
      }
      if (type == 'IEND') break;
      i = end + 4;
    }
    return null;
  }
  // Video: search the bytes for a JSON object that holds "class_type".
  final s = latin1.decode(b);
  var at = s.indexOf('"class_type"');
  while (at >= 0) {
    // Walk back to each "{" before it and try to parse a balanced object from there.
    var start = s.lastIndexOf('{"', at);
    var tries = 0;
    while (start >= 0 && tries++ < 6) {
      final end = _matchBrace(s, start);
      if (end > at) {
        final w = _tryWorkflow(utf8.decode(latin1.encode(s.substring(start, end + 1)), allowMalformed: true));
        if (w != null) return w;
      }
      start = start == 0 ? -1 : s.lastIndexOf('{"', start - 1);
    }
    at = s.indexOf('"class_type"', at + 12);
  }
  return null;
}

int _matchBrace(String s, int start) {
  var depth = 0;
  var inStr = false;
  for (var i = start; i < s.length && i < start + 2000000; i++) {
    final c = s.codeUnitAt(i);
    if (inStr) {
      if (c == 0x5C) {
        i++;
      } else if (c == 0x22) {
        inStr = false;
      }
    } else if (c == 0x22) {
      inStr = true;
    } else if (c == 0x7B) {
      depth++;
    } else if (c == 0x7D) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

Map<String, dynamic>? _tryWorkflow(String text) {
  try {
    var j = jsonDecode(text);
    if (j is Map && j['prompt'] is Map) j = j['prompt'];
    if (j is Map<String, dynamic> && j.values.any((v) => v is Map && v['class_type'] != null)) return j;
  } catch (_) {}
  return null;
}

/// Human-readable lines describing a generation.
List<(String, String)> describeGeneration({
  required Map<String, dynamic> asset,
  Map<String, dynamic>? workflow,
  double? jobSeconds,
  bool isVideo = false,
}) {
  final out = <(String, String)>[];
  final meta = (asset['metadata'] as Map?) ?? const {};
  final cg = (((asset['user_metadata'] as Map?) ?? const {})['comfygen'] as Map?) ?? const {};
  String num2(Object? v) => v is num ? (v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2)) : '$v';

  final w = meta['width'] ?? cg['width'];
  final h = meta['height'] ?? cg['height'];
  if (w != null && h != null) out.add(('Resolution', '$w × $h'));
  if (isVideo) {
    final d = meta['duration'] ?? cg['seconds'];
    if (d != null) out.add(('Length', '${num2(d)} s'));
    if (meta['fps'] != null) out.add(('Frame rate', '${num2(meta['fps'])} fps'));
    if (meta['frame_count'] != null) out.add(('Frames', '${meta['frame_count']}'));
  }
  final took = (cg['took_seconds'] as num?)?.toDouble() ?? jobSeconds;
  out.add((
    'Generation time',
    took == null
        ? 'not recorded'
        : took >= 60
        ? '${(took / 60).toStringAsFixed(1)} min'
        : '${took.toStringAsFixed(1)} s',
  ));
  if (cg['model'] != null) out.add(('Model', '${cg['model']}'));
  if (cg['custom_workflow'] == true) out.add(('Setup', 'Custom workflow'));
  if (cg['aspect'] != null) out.add(('Aspect', '${cg['aspect']}'));
  if (cg['megapixels'] != null) out.add(('Megapixels', num2(cg['megapixels'])));
  if (cg['steps'] != null) out.add(('Steps', '${cg['steps']}'));
  if (cg['cfg'] != null) out.add(('Guidance (CFG)', num2(cg['cfg'])));
  if (cg['seed'] != null) out.add(('Seed', '${cg['seed']}'));
  if (cg['app'] != null) out.add(('Made on', cg['app'] == 'mac' ? 'Mac' : 'Windows'));

  // Details from the embedded workflow.
  final wf = workflow ?? const <String, dynamic>{};
  final files = <String>[];
  final loras = <String>[];
  String? sampler, scheduler, startImage, denoise;
  Object? wfSteps, wfCfg, wfSeed;
  String? wfPrompt;
  for (final node in wf.values.whereType<Map>()) {
    final t = '${node['class_type']}';
    final i = (node['inputs'] as Map?) ?? const {};
    String base(Object? v) => '$v'.replaceAll('\\', '/').split('/').last;
    for (final k in ['ckpt_name', 'unet_name', 'clip_name', 'clip_name1', 'clip_name2', 'vae_name']) {
      if (i[k] is String) files.add(base(i[k]));
    }
    if (i['lora_name'] is String) {
      final st = i['strength_model'] ?? i['strength'];
      loras.add('${base(i['lora_name'])}${st != null ? ' (${num2(st)})' : ''}');
    }
    if (t.startsWith('KSampler') || t == 'SamplerCustomAdvanced' || t == 'KSamplerSelect') {
      sampler ??= i['sampler_name'] as String?;
      scheduler ??= i['scheduler'] as String?;
      wfSteps ??= i['steps'] is num ? i['steps'] : null;
      wfCfg ??= i['cfg'] is num ? i['cfg'] : null;
      wfSeed ??= i['seed'] is num ? i['seed'] : (i['noise_seed'] is num ? i['noise_seed'] : null);
      if (i['denoise'] is num && i['denoise'] != 1 && i['denoise'] != 1.0) denoise = num2(i['denoise']);
    }
    if (t == 'BasicScheduler') scheduler ??= i['scheduler'] as String?;
    if (t == 'LoadImage' && i['image'] is String) startImage = '${i['image']}';
    if (t == 'CLIPTextEncode' && i['text'] is String && (i['text'] as String).isNotEmpty) wfPrompt ??= i['text'];
  }
  if (cg['steps'] == null && wfSteps != null) out.add(('Steps', '$wfSteps'));
  if (cg['cfg'] == null && wfCfg != null) out.add(('Guidance (CFG)', num2(wfCfg)));
  if (cg['seed'] == null && wfSeed != null) out.add(('Seed', '$wfSeed'));
  if (sampler != null) out.add(('Sampler', sampler));
  if (scheduler != null) out.add(('Scheduler', scheduler));
  if (denoise != null) out.add(('Denoise', denoise));
  if (files.isNotEmpty) out.add(('Model files', files.toSet().join(', ')));
  if (loras.isNotEmpty) out.add(('LoRAs', loras.join(', ')));
  if (startImage != null || cg['start_image'] == true) out.add(('Start image', startImage ?? 'yes'));
  final prompt = cg['prompt'] ?? wfPrompt;
  if (prompt != null && '$prompt'.isNotEmpty) out.add(('Prompt', '$prompt'));
  if (cg['negative'] != null && '${cg['negative']}'.isNotEmpty) out.add(('Negative', '${cg['negative']}'));
  return out;
}
